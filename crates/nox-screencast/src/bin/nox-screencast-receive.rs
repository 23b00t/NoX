//! nox-screencast-receive (VM): H.264 from dom0 on stdin, offered as a
//! PipeWire video source; prints the node id on stdout once the node exists
//! and runs until the stream ends (then exits 0).
//!
//! GStreamer only decodes (fdsrc → h264parse → avdec_h264 → videoconvert →
//! BGRx → appsink). The node is a PipeWire stream of its own, driver of its
//! graph (PipeWire allocates the memfd buffers), like the screencast streams of
//! xdg-desktop-portal-wlr: format BGRx, the frame's size, framerate 0/1
//! (variable; Chromium asks for exactly that) with a maxFramerate range.
//! A new frame size renegotiates the format; consumers may come and go
//! (GStreamer's `pipewiresink mode=provide` doesn't survive that).
//!
//! `nox-screencast-receive <node name>`

use std::cell::{Cell, RefCell};
use std::process::ExitCode;
use std::rc::Rc;
use std::thread;

use gstreamer as gst;
use gstreamer::prelude::*;
use gstreamer_app::AppSink;
use pipewire as pw;
use pw::spa::param::format::{FormatProperties, MediaSubtype, MediaType};
use pw::spa::param::{video::VideoFormat, ParamType};
use pw::spa::pod::{object, property, serialize::PodSerializer, Object, Pod, Property, Value};
use pw::spa::utils::{Direction, Fraction, Rectangle, SpaTypes};
use pw::stream::{StreamFlags, StreamRc, StreamState};

/// One decoded picture, rows packed (stride = width * 4)
struct Frame {
    width: u32,
    height: u32,
    data: gst::MappedBuffer<gst::buffer::Readable>,
}

enum Msg {
    Frame(Frame),
    End,
}

/// What the PipeWire side knows
#[derive(Default)]
struct State {
    /// The newest frame; a consumer that (re)connects gets it right away
    last: RefCell<Option<Frame>>,
    /// `last` not yet handed out
    fresh: Cell<bool>,
    node_printed: Cell<bool>,
}

fn serialize(object: Object) -> Vec<u8> {
    let out = std::io::Cursor::new(Vec::new());
    let (out, _) = PodSerializer::serialize(out, &Value::Object(object)).expect("pod serializes");
    out.into_inner()
}

fn format_pod(width: u32, height: u32) -> Vec<u8> {
    let fps = |num| Fraction { num, denom: 1 };
    serialize(object!(
        SpaTypes::ObjectParamFormat,
        ParamType::EnumFormat,
        property!(FormatProperties::MediaType, Id, MediaType::Video),
        property!(FormatProperties::MediaSubtype, Id, MediaSubtype::Raw),
        property!(FormatProperties::VideoFormat, Id, VideoFormat::BGRx),
        property!(
            FormatProperties::VideoSize,
            Rectangle,
            Rectangle { width, height }
        ),
        property!(FormatProperties::VideoFramerate, Fraction, fps(0)),
        property!(
            FormatProperties::VideoMaxFramerate,
            Choice,
            Range,
            Fraction,
            fps(60),
            fps(1),
            fps(60)
        ),
    ))
}

fn buffers_pod(width: u32, height: u32) -> Vec<u8> {
    use pw::spa::sys;
    let int = |key, value| Property::new(key, Value::Int(value));
    let stride = width as i32 * 4;
    serialize(Object {
        type_: sys::SPA_TYPE_OBJECT_ParamBuffers,
        id: sys::SPA_PARAM_Buffers,
        properties: vec![
            int(sys::SPA_PARAM_BUFFERS_buffers, 4),
            int(sys::SPA_PARAM_BUFFERS_blocks, 1),
            int(sys::SPA_PARAM_BUFFERS_size, stride * height as i32),
            int(sys::SPA_PARAM_BUFFERS_stride, stride),
            int(sys::SPA_PARAM_BUFFERS_dataType, 1 << sys::SPA_DATA_MemFd),
        ],
    })
}

/// Decodes stdin on the GStreamer side and sends frames to the main loop
fn decode(sender: &pw::channel::Sender<Msg>) -> Result<(), gst::glib::Error> {
    gst::init()?;
    let pipeline = gst::parse::launch(
        "fdsrc fd=0 ! h264parse ! avdec_h264 ! videoconvert \
         ! video/x-raw,format=BGRx ! appsink name=sink max-buffers=2 drop=true sync=false",
    )?;
    let sink = pipeline
        .downcast_ref::<gst::Bin>()
        .and_then(|p| p.by_name("sink"));
    let sink = sink.and_downcast::<AppSink>().expect("an appsink");
    if pipeline.set_state(gst::State::Playing).is_ok() {
        while let Ok(sample) = sink.pull_sample() {
            let size = |name| {
                let value = sample.caps()?.structure(0)?.get::<i32>(name).ok()?;
                u32::try_from(value).ok()
            };
            let (Some(width), Some(height)) = (size("width"), size("height")) else {
                continue;
            };
            let Some(Ok(data)) = sample
                .buffer_owned()
                .map(|b| b.into_mapped_buffer_readable())
            else {
                continue;
            };
            if data.len() != (width * height * 4) as usize {
                continue;
            }
            let frame = Frame {
                width,
                height,
                data,
            };
            if sender.send(Msg::Frame(frame)).is_err() {
                break;
            }
        }
    }
    let _ = pipeline.set_state(gst::State::Null);
    Ok(())
}

fn run(name: &str) -> Result<(), pw::Error> {
    pw::init();
    let mainloop = pw::main_loop::MainLoopRc::new(None)?;
    let context = pw::context::ContextRc::new(&mainloop, None)?;
    let core = context.connect_rc(None)?;
    let props = pw::properties::properties! {
        *pw::keys::MEDIA_TYPE => "Video",
        *pw::keys::MEDIA_CATEGORY => "Source",
        *pw::keys::MEDIA_CLASS => "Video/Source",
        *pw::keys::NODE_NAME => name,
        *pw::keys::NODE_DESCRIPTION => "dom0",
    };
    let stream = StreamRc::new(core, name, props)?;
    let state = Rc::new(State::default());

    let _listener = stream
        .add_local_listener_with_user_data(state.clone())
        .state_changed(|stream, state, _old, new| match new {
            StreamState::Paused if !state.node_printed.replace(true) => {
                println!("{}", stream.node_id());
            }
            StreamState::Streaming => {
                state.fresh.set(true);
                let _ = stream.trigger_process();
            }
            StreamState::Error(e) => eprintln!("nox-screencast-receive: stream error: {e}"),
            _ => {}
        })
        .param_changed(|stream, state, id, param| {
            // The consumer fixed the format: tell it how the buffers look
            if id != ParamType::Format.as_raw() || param.is_none() {
                return;
            }
            if let Some(f) = &*state.last.borrow() {
                let bytes = buffers_pod(f.width, f.height);
                let _ = stream.update_params(&mut [Pod::from_bytes(&bytes).expect("a pod")]);
            }
        })
        .process(|stream, state| {
            let last = state.last.borrow();
            let (Some(frame), true) = (&*last, state.fresh.replace(false)) else {
                return;
            };
            let Some(mut buffer) = stream.dequeue_buffer() else {
                return;
            };
            let Some(d) = buffer.datas_mut().first_mut() else {
                return;
            };
            let mut n = 0;
            if let Some(slice) = d.data() {
                n = slice.len().min(frame.data.len());
                slice[..n].copy_from_slice(&frame.data[..n]);
            }
            let chunk = d.chunk_mut();
            *chunk.offset_mut() = 0;
            *chunk.stride_mut() = frame.width as i32 * 4;
            *chunk.size_mut() = n as u32;
        })
        .register()?;

    let (sender, receiver) = pw::channel::channel::<Msg>();
    let _attached = receiver.attach(mainloop.loop_(), {
        let (mainloop, stream) = (mainloop.clone(), stream.clone());
        move |msg| {
            let Msg::Frame(frame) = msg else {
                return mainloop.quit();
            };
            let size = (frame.width, frame.height);
            let old = state.last.replace(Some(frame));
            state.fresh.set(true);
            if old.as_ref().map(|f| (f.width, f.height)) != Some(size) {
                let bytes = format_pod(size.0, size.1);
                let params = &mut [Pod::from_bytes(&bytes).expect("a pod")];
                let result = match old {
                    Some(_) => stream.update_params(params),
                    None => stream.connect(
                        Direction::Output,
                        None,
                        StreamFlags::DRIVER | StreamFlags::MAP_BUFFERS,
                        params,
                    ),
                };
                if let Err(e) = result {
                    eprintln!("nox-screencast-receive: format: {e}");
                }
            }
            // A consumer that is streaming gets the frame now
            if stream.state() == StreamState::Streaming {
                let _ = stream.trigger_process();
            }
        }
    });

    thread::spawn(move || {
        if let Err(e) = decode(&sender) {
            eprintln!("nox-screencast-receive: decode: {e}");
        }
        let _ = sender.send(Msg::End);
    });
    mainloop.run();
    Ok(())
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [name] = args.as_slice() else {
        eprintln!("usage: nox-screencast-receive <node name>");
        return ExitCode::from(2);
    };
    match run(name) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("nox-screencast-receive: {e}");
            ExitCode::FAILURE
        }
    }
}
