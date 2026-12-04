mod reference;

use self::reference::ReferenceCapture;
use crate::{events::Events, processing::SAMPLES};
use lyaudio_virtual_mic::aec::AecBackend;
use std::time::{Duration, Instant};

#[derive(Clone, Copy, PartialEq, Eq)]
enum Status {
    Waiting,
    Active,
    Bypass,
}

impl Status {
    fn announce(self, backend: AecBackend, events: &Events) {
        let (state, message) = match self {
            Self::Waiting => ("waiting", "正在等待可匹配的音响参考"),
            Self::Active => ("active", "正在消除所选音响的回声"),
            Self::Bypass => ("bypass", "音响参考暂不可用，已跳过回声消除"),
        };
        events.aec(state, &format!("{} · {message}", backend.as_str()));
    }
}

pub struct EchoSession {
    engine: ReferenceCapture,
    backend: AecBackend,
    reported: Status,
    candidate: Status,
    changed: Instant,
}

impl EchoSession {
    pub fn open(endpoint: &str, backend: AecBackend, events: &Events) -> Option<Self> {
        match ReferenceCapture::open(endpoint, backend) {
            Ok(engine) => {
                Status::Waiting.announce(backend, events);
                Some(Self {
                    engine,
                    backend,
                    reported: Status::Waiting,
                    candidate: Status::Waiting,
                    changed: Instant::now(),
                })
            }
            Err(e) => {
                events.aec(
                    "bypass",
                    &format!("{} · {e}；已跳过回声消除", backend.as_str()),
                );
                None
            }
        }
    }

    pub fn process(&mut self, samples: &mut [i16; SAMPLES], events: &Events) {
        let state = self.engine.process(samples);
        if state != self.candidate {
            self.candidate = state;
            self.changed = Instant::now();
        }
        if state != self.reported
            && (state == Status::Bypass || self.changed.elapsed() >= Duration::from_millis(150))
        {
            state.announce(self.backend, events);
            self.reported = state;
        }
    }
}
