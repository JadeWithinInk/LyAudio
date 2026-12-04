mod reference;

use self::reference::ReferenceCapture;
use crate::{events::Events, processing::SAMPLES};
use std::time::{Duration, Instant};

#[derive(Clone, Copy, PartialEq, Eq)]
enum Status {
    Waiting,
    Active,
    Bypass,
}

impl Status {
    fn announce(self, events: &Events) {
        let (state, message) = match self {
            Self::Waiting => ("waiting", "正在等待可匹配的音响参考"),
            Self::Active => ("active", "正在消除所选音响的回声"),
            Self::Bypass => ("bypass", "音响参考暂不可用，已跳过回声消除"),
        };
        events.aec(state, message);
    }
}

pub struct EchoSession {
    engine: ReferenceCapture,
    reported: Status,
    candidate: Status,
    changed: Instant,
}

impl EchoSession {
    pub fn open(endpoint: &str, events: &Events) -> Option<Self> {
        match ReferenceCapture::open(endpoint) {
            Ok(engine) => {
                Status::Waiting.announce(events);
                Some(Self {
                    engine,
                    reported: Status::Waiting,
                    candidate: Status::Waiting,
                    changed: Instant::now(),
                })
            }
            Err(e) => {
                events.aec("bypass", &format!("{e}；已跳过回声消除"));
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
            state.announce(events);
            self.reported = state;
        }
    }
}
