//! One phone on the cable, from the moment it is in accessory mode until it is unplugged.
//!
//! The app on the phone speaks first (`HELLO`), the computer answers, and from then on IP packets
//! flow both ways. A phone that sends packets outside a session is told to say `HELLO` again. Each side sends `PING` when it has nothing else to say, so a side that falls
//! silent is noticed within a few seconds: the phone then drops its tunnel and goes back to its
//! own network, and the computer shows that it is waiting (docs/PROTOCOL.md, section 3).

use crate::{
    cable::{CableIn, CableOut},
    dns::Resolver,
    frame,
    pipe::{PacketPipe, QUEUE},
    relay::{self, Counters},
};
use std::{
    io,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};
use tokio::{sync::mpsc, task::JoinHandle, time::timeout};

/// A side with nothing to send says so this often.
const KEEPALIVE: Duration = Duration::from_secs(2);
/// A side that has heard nothing for this long considers the other one gone.
const SILENCE: Duration = Duration::from_secs(6);
/// A phone that keeps sending packets outside a session is told so this often at most.
const AGAIN_EVERY: Duration = Duration::from_secs(1);
const PROTOCOL: u64 = 1;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum State {
    /// The phone is in accessory mode but its app has not spoken, or stopped sharing.
    Waiting,
    /// Packets are flowing. `app` is the version of the app on the phone.
    Sharing { app: String },
}

/// A running link. Dropping it stops everything without telling the phone; `stop` tells it first.
pub struct Link {
    control: mpsc::Sender<Vec<u8>>,
    /// Set by `stop`: the phone's next `HELLO` is left unanswered.
    leaving: Arc<AtomicBool>,
    /// For tests, see [`Link::amnesia`].
    amnesia: Arc<AtomicBool>,
    task: JoinHandle<io::Error>,
}

impl Link {
    pub fn start(
        from_phone: impl CableIn,
        to_phone: impl CableOut,
        counters: Arc<Counters>,
        resolver: Arc<Resolver>,
        on_state: impl Fn(State) + Send + 'static,
    ) -> Self {
        let (control, receiver) = mpsc::channel(8);
        let leaving = Arc::new(AtomicBool::new(false));
        let amnesia = Arc::new(AtomicBool::new(false));
        let controls = Controls { sender: control.clone(), receiver, leaving: leaving.clone(), amnesia: amnesia.clone() };
        let task = tokio::spawn(run(from_phone, to_phone, controls, counters, resolver, on_state));
        Self { control, leaving, amnesia, task }
    }

    /// For tests (tools/e2e.sh): once set, the link forgets its session without a word, as this
    /// program does when it is restarted with the cable still plugged in. The phone has to find
    /// out and start over.
    pub fn amnesia(&self) -> Arc<AtomicBool> {
        self.amnesia.clone()
    }

    /// Resolves when the phone is unplugged or the cable fails.
    pub async fn ended(&mut self) -> io::Error {
        match (&mut self.task).await {
            Ok(error) => error,
            Err(join) => io::Error::other(join),
        }
    }

    /// Tells the phone to drop its tunnel now, then stops. Nothing more is reported once this
    /// returns.
    pub async fn stop(mut self) {
        self.leaving.store(true, Ordering::Relaxed);
        let _ = self.control.try_send(vec![frame::BYE]);
        tokio::time::sleep(Duration::from_millis(150)).await;
        self.task.abort();
        let _ = (&mut self.task).await;
    }
}

impl Drop for Link {
    fn drop(&mut self) {
        self.task.abort();
    }
}

/// The control messages of a link: where to queue one, where the writer takes them, and whether
/// the computer has said goodbye.
struct Controls {
    sender: mpsc::Sender<Vec<u8>>,
    receiver: mpsc::Receiver<Vec<u8>>,
    leaving: Arc<AtomicBool>,
    amnesia: Arc<AtomicBool>,
}

async fn run(
    mut from_phone: impl CableIn,
    to_phone: impl CableOut,
    controls: Controls,
    counters: Arc<Counters>,
    resolver: Arc<Resolver>,
    on_state: impl Fn(State),
) -> io::Error {
    let Controls { sender: control, receiver: control_rx, leaving, amnesia } = controls;
    let (to_phone_tx, to_phone_rx) = mpsc::channel::<Vec<u8>>(QUEUE);
    let mut writer = AbortOnDrop(tokio::spawn(write_loop(to_phone, control_rx, to_phone_rx)));

    let mut session: Option<Session> = None;
    let mut pace = Pace::new("from the phone");
    on_state(State::Waiting);
    // This program may have been restarted while the cable stayed plugged in. A phone that still
    // has a tunnel from before would send its traffic to a session that no longer exists: it is
    // told to start over.
    let _ = control.send(vec![frame::AGAIN]).await;
    let mut asked_again = tokio::time::Instant::now();

    loop {
        let read = tokio::select! {
            read = timeout(SILENCE, from_phone.read()) => read,
            // A cable that no longer takes anything is as closed as one that gives nothing.
            ended = &mut writer.0 => return match ended {
                Ok(Err(error)) => error,
                Ok(Ok(())) => io::ErrorKind::BrokenPipe.into(),
                Err(join) => io::Error::other(join),
            },
        };
        if amnesia.swap(false, Ordering::Relaxed) && session.take().is_some() {
            on_state(State::Waiting);
        }
        let transfer = match read {
            Ok(Ok(transfer)) => {
                pace.count(transfer.len());
                transfer
            }
            Ok(Err(error)) => return error,
            Err(_) => {
                if session.take().is_some() {
                    on_state(State::Waiting);
                }
                continue;
            }
        };
        for payload in frame::payloads(&transfer) {
            if frame::is_ip_packet(payload) {
                match &session {
                    Some(active) => {
                        // Waiting here when the stack is busy slows the phone down instead of
                        // piling packets up.
                        if active.packets.send(payload.to_vec()).await.is_err() {
                            // The relay stopped. The phone is not left with a tunnel that leads
                            // nowhere: it is told to start over, and asks for a new session.
                            log::warn!("the relay stopped, starting over");
                            session = None;
                            let _ = control.send(vec![frame::AGAIN]).await;
                            asked_again = tokio::time::Instant::now();
                            on_state(State::Waiting);
                        }
                    }
                    // A packet outside a session: the phone has a tunnel this side knows nothing
                    // of. After this side's own goodbye, it is only a packet that was on its way.
                    None => {
                        if !leaving.load(Ordering::Relaxed) && asked_again.elapsed() >= AGAIN_EVERY {
                            asked_again = tokio::time::Instant::now();
                            let _ = control.try_send(vec![frame::AGAIN]);
                        }
                    }
                }
                continue;
            }
            match payload[0] {
                frame::HELLO => {
                    let hello: serde_json::Value = serde_json::from_slice(&payload[1..]).unwrap_or_default();
                    if hello["v"].as_u64() != Some(PROTOCOL) || leaving.load(Ordering::Relaxed) {
                        continue;
                    }
                    // The phone says how large a packet it takes, the computer picks.
                    let largest = hello["mtu"].as_u64().unwrap_or(1500).clamp(1280, frame::MAX_PAYLOAD as u64) as u16;
                    let mtu = largest.min(frame::PACKED_MTU as u16);
                    let app = hello["app"].as_str().unwrap_or("").chars().take(32).collect::<String>();

                    let (packets, packets_rx) = mpsc::channel::<Vec<u8>>(QUEUE);
                    let pipe = PacketPipe::new(packets_rx, to_phone_tx.clone());
                    let relay = tokio::spawn(relay::run(pipe, mtu, counters.clone(), resolver.clone()));
                    session = Some(Session { _relay: AbortOnDrop(relay), packets });

                    let answer = serde_json::json!({ "v": PROTOCOL, "mtu": mtu, "ipv6": relay::has_ipv6(), "core": env!("CARGO_PKG_VERSION") });
                    let mut message = vec![frame::HELLO];
                    message.extend_from_slice(answer.to_string().as_bytes());
                    let _ = control.send(message).await;
                    on_state(State::Sharing { app });
                }
                frame::BYE => {
                    if session.take().is_some() {
                        on_state(State::Waiting);
                    }
                }
                _ => {}
            }
        }
    }
}

/// Sends what waits for the phone, control messages first, as many frames per transfer as fit.
/// With nothing to send it says `PING`.
async fn write_loop(mut to_phone: impl CableOut, mut control: mpsc::Receiver<Vec<u8>>, mut packets: mpsc::Receiver<Vec<u8>>) -> io::Result<()> {
    let mut held: Option<Vec<u8>> = None;
    let mut pace = Pace::new("to the phone");
    // A previous run of this program may have been stopped in the middle of a transfer, which the
    // phone is still reading. An empty one ends it, so that the next is read on its own.
    to_phone.write(frame::EMPTY_TRANSFER.to_vec()).await?;
    loop {
        let first = match held.take() {
            Some(payload) => payload,
            None => tokio::select! {
                biased;
                message = control.recv() => match message {
                    Some(message) => message,
                    None => return Ok(()),
                },
                packet = packets.recv() => match packet {
                    Some(packet) => packet,
                    None => return Ok(()),
                },
                _ = tokio::time::sleep(KEEPALIVE) => vec![frame::PING],
            },
        };
        let mut transfer = Vec::with_capacity(frame::TRANSFER_SIZE);
        frame::push(&mut transfer, &first);
        loop {
            // Whatever already waits goes into the same transfer.
            let waiting = match control.try_recv() {
                Ok(message) => Some(message),
                Err(_) => packets.try_recv().ok(),
            };
            let next = match waiting {
                Some(next) => next,
                // Nothing more for now: the transfer leaves at once if the cable is free. While
                // the phone is still taking an earlier one, it waits for company instead. The
                // phone takes one transfer at a time, and a full one costs the cable barely more
                // than a nearly empty one.
                None if !to_phone.busy().await? => break,
                None => tokio::select! {
                    freed = to_phone.freed() => {
                        freed?;
                        break;
                    }
                    message = control.recv() => match message {
                        Some(message) => message,
                        None => return Ok(()),
                    },
                    packet = packets.recv() => match packet {
                        Some(packet) => packet,
                        None => return Ok(()),
                    },
                },
            };
            if frame::fits(&transfer, next.len()) {
                frame::push(&mut transfer, &next);
            } else {
                held = Some(next);
                break;
            }
        }
        frame::finish(&mut transfer);
        pace.count(transfer.len());
        to_phone.write(transfer).await?;
    }
}

/// For debugging: how many transfers went one way in the last second, and how full they were.
struct Pace {
    way: &'static str,
    since: tokio::time::Instant,
    transfers: u32,
    bytes: usize,
}

impl Pace {
    fn new(way: &'static str) -> Self {
        Self { way, since: tokio::time::Instant::now(), transfers: 0, bytes: 0 }
    }

    fn count(&mut self, bytes: usize) {
        self.transfers += 1;
        self.bytes += bytes;
        if self.since.elapsed() >= Duration::from_secs(1) {
            if self.transfers > 50 {
                log::debug!("{}: {} transfers, {} bytes each on average", self.way, self.transfers, self.bytes / self.transfers as usize);
            }
            *self = Self::new(self.way);
        }
    }
}

/// What lasts from one `HELLO` of the app to its `BYE`, its silence or the next `HELLO`.
struct Session {
    /// The relay, stopped with the session along with every connection it carries.
    _relay: AbortOnDrop<io::Result<()>>,
    /// Feeds the relay the phone's packets.
    packets: mpsc::Sender<Vec<u8>>,
}

struct AbortOnDrop<T>(JoinHandle<T>);

impl<T> Drop for AbortOnDrop<T> {
    fn drop(&mut self) {
        self.0.abort();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Mutex, atomic::AtomicUsize};
    use tokio::sync::watch;

    /// The phone's end of a pretend cable.
    struct Phone {
        say: mpsc::UnboundedSender<io::Result<Vec<u8>>>,
        heard: mpsc::UnboundedReceiver<Vec<u8>>,
        waiting: Arc<AtomicUsize>,
        taken: watch::Sender<u32>,
        broken: Arc<AtomicBool>,
    }

    struct FromPhone(mpsc::UnboundedReceiver<io::Result<Vec<u8>>>);

    struct ToPhone {
        heard: mpsc::UnboundedSender<Vec<u8>>,
        /// Transfers the phone has not taken yet. A phone that is not `slow` takes them at once.
        waiting: Arc<AtomicUsize>,
        taken: watch::Receiver<u32>,
        slow: bool,
        broken: Arc<AtomicBool>,
    }

    impl CableIn for FromPhone {
        async fn read(&mut self) -> io::Result<Vec<u8>> {
            match self.0.recv().await {
                Some(transfer) => transfer,
                None => std::future::pending().await,
            }
        }
    }

    impl CableOut for ToPhone {
        async fn write(&mut self, transfer: Vec<u8>) -> io::Result<()> {
            if self.broken.load(Ordering::SeqCst) {
                return Err(io::ErrorKind::BrokenPipe.into());
            }
            if self.slow {
                self.waiting.fetch_add(1, Ordering::SeqCst);
            }
            let _ = self.heard.send(transfer);
            Ok(())
        }

        async fn busy(&mut self) -> io::Result<bool> {
            self.taken.borrow_and_update();
            Ok(self.waiting.load(Ordering::SeqCst) > 0)
        }

        async fn freed(&mut self) -> io::Result<()> {
            if self.taken.changed().await.is_err() {
                std::future::pending::<()>().await;
            }
            Ok(())
        }
    }

    fn cable(slow: bool) -> (Phone, FromPhone, ToPhone) {
        let (say, said) = mpsc::unbounded_channel();
        let (heard_tx, heard) = mpsc::unbounded_channel();
        let waiting = Arc::new(AtomicUsize::new(0));
        let (taken_tx, taken) = watch::channel(0);
        let broken = Arc::new(AtomicBool::new(false));
        let phone = Phone { say, heard, waiting: waiting.clone(), taken: taken_tx, broken: broken.clone() };
        (phone, FromPhone(said), ToPhone { heard: heard_tx, waiting, taken, slow, broken })
    }

    impl Phone {
        /// The payloads of the next transfer, or `None` when none comes for a moment.
        async fn next(&mut self) -> Option<Vec<Vec<u8>>> {
            self.next_within(Duration::from_millis(100)).await
        }

        async fn next_within(&mut self, patience: Duration) -> Option<Vec<Vec<u8>>> {
            let transfer = timeout(patience, self.heard.recv()).await.ok()??;
            assert!(transfer.len() <= frame::TRANSFER_SIZE);
            assert_ne!(transfer.len() % 512, 0, "the phone's read would not return");
            Some(frame::payloads(&transfer).map(<[u8]>::to_vec).collect())
        }

        /// The phone takes the oldest transfer on its way.
        fn take(&self) {
            self.waiting.fetch_sub(1, Ordering::SeqCst);
            self.taken.send_modify(|taken| *taken += 1);
        }

        fn say(&self, payload: &[u8]) {
            let mut transfer = Vec::new();
            frame::push(&mut transfer, payload);
            frame::finish(&mut transfer);
            let _ = self.say.send(Ok(transfer));
        }

        fn hello(&self, mtu: u32) {
            let mut payload = vec![frame::HELLO];
            payload.extend_from_slice(serde_json::json!({ "v": 1, "mtu": mtu, "app": "0.1.0" }).to_string().as_bytes());
            self.say(&payload);
        }
    }

    fn packet(len: usize) -> Vec<u8> {
        vec![0x45; len]
    }

    struct Writer {
        phone: Phone,
        packets: mpsc::Sender<Vec<u8>>,
        _control: mpsc::Sender<Vec<u8>>,
        _task: AbortOnDrop<io::Result<()>>,
    }

    /// A writer whose phone has already taken the empty transfer every writer begins with.
    async fn writer() -> Writer {
        let (mut phone, _, to_phone) = cable(true);
        let (control, control_rx) = mpsc::channel(8);
        let (packets, packets_rx) = mpsc::channel(QUEUE);
        let task = AbortOnDrop(tokio::spawn(write_loop(to_phone, control_rx, packets_rx)));
        assert_eq!(phone.next().await, Some(vec![]), "a writer begins with an empty transfer");
        phone.take();
        Writer { phone, packets, _control: control, _task: task }
    }

    #[tokio::test(start_paused = true)]
    async fn a_packet_leaves_at_once_when_the_cable_is_free() {
        let mut w = writer().await;
        w.packets.send(packet(40)).await.unwrap();
        assert_eq!(w.phone.next().await, Some(vec![packet(40)]));
    }

    #[tokio::test(start_paused = true)]
    async fn packets_wait_for_company_while_the_phone_takes_an_earlier_transfer() {
        let mut w = writer().await;
        w.packets.send(packet(1500)).await.unwrap();
        assert_eq!(w.phone.next().await, Some(vec![packet(1500)]));

        w.packets.send(packet(40)).await.unwrap();
        w.packets.send(packet(60)).await.unwrap();
        assert_eq!(w.phone.next().await, None);
        w.packets.send(packet(80)).await.unwrap();
        assert_eq!(w.phone.next().await, None);

        w.phone.take();
        assert_eq!(w.phone.next().await, Some(vec![packet(40), packet(60), packet(80)]));
    }

    #[tokio::test(start_paused = true)]
    async fn a_full_transfer_does_not_wait() {
        let mut w = writer().await;
        w.packets.send(packet(1500)).await.unwrap();
        assert_eq!(w.phone.next().await, Some(vec![packet(1500)]));

        for _ in 0..3 {
            w.packets.send(packet(frame::PACKED_MTU)).await.unwrap();
        }
        assert_eq!(w.phone.next().await, Some(vec![packet(frame::PACKED_MTU), packet(frame::PACKED_MTU)]));
        // The third one is alone: it waits for the phone.
        assert_eq!(w.phone.next().await, None);
        w.phone.take();
        assert_eq!(w.phone.next().await, Some(vec![packet(frame::PACKED_MTU)]));
    }

    #[tokio::test(start_paused = true)]
    async fn nothing_is_lost_or_reordered_under_load() {
        let mut w = writer().await;
        let sizes: Vec<usize> = (0..400).map(|i| 40 + (i * 977) % 8000).collect();
        for &len in &sizes {
            let mut packet = packet(len);
            packet[1] = (len % 251) as u8;
            w.packets.send(packet).await.unwrap();
        }
        let mut got = Vec::new();
        while got.len() < sizes.len() {
            match w.phone.next().await {
                Some(payloads) => got.extend(payloads.into_iter().map(|payload| payload.len())),
                // Waiting for the phone: it takes one.
                None => w.phone.take(),
            }
        }
        assert_eq!(got, sizes);
    }

    #[tokio::test(start_paused = true)]
    async fn silence_is_filled_with_a_ping() {
        let mut w = writer().await;
        assert_eq!(w.phone.next_within(KEEPALIVE + Duration::from_millis(100)).await, Some(vec![vec![frame::PING]]));
    }

    type States = Arc<Mutex<Vec<State>>>;

    fn unheard_link() -> (Phone, Link, States) {
        let (phone, from_phone, to_phone) = cable(false);
        let states = States::default();
        let seen = states.clone();
        let link = Link::start(from_phone, to_phone, Arc::new(Counters::default()), Arc::new(Resolver::system()), move |state| seen.lock().unwrap().push(state));
        (phone, link, states)
    }

    /// A link whose phone has already heard how every link begins.
    async fn link() -> (Phone, Link, States) {
        let (mut phone, link, states) = unheard_link();
        assert_eq!(phone.next().await, Some(vec![]));
        assert_eq!(phone.next().await, Some(vec![vec![frame::AGAIN]]));
        (phone, link, states)
    }

    fn ip_packet() -> Vec<u8> {
        let mut packet = vec![0u8; 40];
        packet[0] = 0x45;
        packet
    }

    #[tokio::test(start_paused = true)]
    async fn the_computer_begins_by_ending_what_was_left_and_asking_the_phone_to_start_over() {
        let (mut phone, _link, states) = unheard_link();
        assert_eq!(phone.next().await, Some(vec![]), "an empty transfer first");
        assert_eq!(phone.next().await, Some(vec![vec![frame::AGAIN]]));
        assert_eq!(*states.lock().unwrap(), vec![State::Waiting]);
    }

    #[tokio::test(start_paused = true)]
    async fn a_phone_with_a_tunnel_this_side_knows_nothing_of_is_told_to_start_over() {
        let (mut phone, _link, _) = link().await;
        tokio::time::sleep(AGAIN_EVERY).await;
        for _ in 0..50 {
            phone.say(&ip_packet());
        }
        // Told once, however many packets came.
        assert_eq!(phone.next().await, Some(vec![vec![frame::AGAIN]]));
        assert_eq!(phone.next().await, None);
        // And again later if it still has not understood.
        tokio::time::sleep(AGAIN_EVERY).await;
        phone.say(&ip_packet());
        assert_eq!(phone.next().await, Some(vec![vec![frame::AGAIN]]));

        // Once it has said hello, its packets are its own business.
        phone.hello(10_000);
        answer(&phone.next().await.unwrap());
        tokio::time::sleep(AGAIN_EVERY).await;
        phone.say(&ip_packet());
        assert_eq!(phone.next().await, None);
    }

    fn answer(payloads: &[Vec<u8>]) -> serde_json::Value {
        assert_eq!(payloads.len(), 1);
        assert_eq!(payloads[0][0], frame::HELLO);
        serde_json::from_slice(&payloads[0][1..]).unwrap()
    }

    #[tokio::test(start_paused = true)]
    async fn the_phone_speaks_first_and_the_computer_picks_the_packet_size() {
        let (mut phone, _link, states) = link().await;
        phone.hello(10_000);
        let hello = answer(&phone.next().await.unwrap());
        assert_eq!(hello["v"], 1);
        assert_eq!(hello["mtu"], frame::PACKED_MTU);
        assert_eq!(hello["core"], env!("CARGO_PKG_VERSION"));
        assert_eq!(*states.lock().unwrap(), vec![State::Waiting, State::Sharing { app: "0.1.0".into() }]);

        // A phone that takes less is given what it takes.
        phone.hello(1500);
        assert_eq!(answer(&phone.next().await.unwrap())["mtu"], 1500);
    }

    #[tokio::test(start_paused = true)]
    async fn another_protocol_version_is_left_unanswered() {
        let (mut phone, _link, states) = link().await;
        let mut payload = vec![frame::HELLO];
        payload.extend_from_slice(br#"{"v":2,"mtu":10000,"app":"9.0.0"}"#);
        phone.say(&payload);
        assert_eq!(phone.next().await, None);
        assert_eq!(*states.lock().unwrap(), vec![State::Waiting]);
    }

    #[tokio::test(start_paused = true)]
    async fn a_session_forgotten_on_this_side_is_started_over_by_the_phone() {
        let (mut phone, link, states) = link().await;
        phone.hello(10_000);
        answer(&phone.next().await.unwrap());
        tokio::time::sleep(AGAIN_EVERY).await;

        link.amnesia().store(true, Ordering::Relaxed);
        phone.say(&ip_packet());
        assert_eq!(phone.next().await, Some(vec![vec![frame::AGAIN]]));
        assert_eq!(states.lock().unwrap().last(), Some(&State::Waiting));
        phone.hello(10_000);
        answer(&phone.next().await.unwrap());
        assert_eq!(states.lock().unwrap().last(), Some(&State::Sharing { app: "0.1.0".into() }));
    }

    #[tokio::test(start_paused = true)]
    async fn a_silent_phone_is_no_longer_shared_with() {
        let (mut phone, _link, states) = link().await;
        phone.hello(10_000);
        phone.next().await.unwrap();
        tokio::time::sleep(SILENCE + Duration::from_secs(1)).await;
        assert_eq!(states.lock().unwrap().last(), Some(&State::Waiting));
    }

    #[tokio::test(start_paused = true)]
    async fn goodbye_from_the_phone_ends_the_sharing() {
        let (mut phone, _link, states) = link().await;
        phone.hello(10_000);
        phone.next().await.unwrap();
        phone.say(&[frame::BYE]);
        phone.next().await;
        assert_eq!(states.lock().unwrap().last(), Some(&State::Waiting));
    }

    #[tokio::test(start_paused = true)]
    async fn after_the_computer_says_goodbye_the_phone_is_not_answered() {
        let (mut phone, link, states) = link().await;
        phone.hello(10_000);
        phone.next().await.unwrap();

        tokio::time::sleep(AGAIN_EVERY).await;
        let stopping = tokio::spawn(link.stop());
        tokio::task::yield_now().await;
        phone.hello(10_000);
        // Nor is a packet that was on its way taken for a tunnel that leads nowhere.
        phone.say(&ip_packet());
        let mut heard = Vec::new();
        while let Some(payloads) = phone.next_within(Duration::from_secs(1)).await {
            heard.extend(payloads);
        }
        assert_eq!(heard, vec![vec![frame::BYE]]);
        stopping.await.unwrap();
        assert_eq!(states.lock().unwrap().len(), 2, "nothing is reported after the goodbye");
    }

    #[tokio::test(start_paused = true)]
    async fn a_cable_that_takes_nothing_more_ends_the_link() {
        let (phone, mut link, _) = link().await;
        phone.broken.store(true, Ordering::SeqCst);
        phone.hello(10_000);
        let error = timeout(Duration::from_secs(10), link.ended()).await.expect("the link ends");
        assert_eq!(error.kind(), io::ErrorKind::BrokenPipe);
    }

    #[tokio::test(start_paused = true)]
    async fn a_cable_that_fails_ends_the_link() {
        let (phone, mut link, _) = link().await;
        phone.say.send(Err(io::ErrorKind::ConnectionReset.into())).unwrap();
        let error = timeout(Duration::from_secs(10), link.ended()).await.expect("the link ends");
        assert_eq!(error.kind(), io::ErrorKind::ConnectionReset);
    }
}
