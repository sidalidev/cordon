//! Watches the USB ports and shares the connection with the phones the user said yes to.
//!
//! A phone that is allowed is asked to switch to accessory mode as soon as it is plugged in. When
//! it comes back as an accessory, a [`Link`] carries its traffic until it is unplugged. A phone
//! that is not allowed yet is only reported, and nothing is sent to it.

use crate::{
    aoa,
    dns::Resolver,
    link::{Link, State},
    ports::{Action, End, Ports},
    relay::Counters,
};
use futures_lite::StreamExt;
use nusb::{DeviceId, DeviceInfo, hotplug::HotplugEvent};
use std::{
    collections::{HashMap, HashSet},
    io,
    sync::{Arc, atomic::Ordering},
    time::{Duration, Instant},
};
use tokio::{
    sync::{mpsc, watch},
    task::JoinHandle,
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PhoneState {
    /// Plugged in, not shared with: the user has not said yes for this phone, or sharing with
    /// it could not start.
    Found,
    /// Asked to switch to accessory mode, not back yet.
    Asking,
    /// In accessory mode, its app silent: not installed, not opened yet, or sharing stopped there.
    Waiting,
    /// Using this computer's connection. `app` is the version of the app on the phone.
    Sharing { app: String },
    /// Unplugged.
    Gone,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Event {
    /// `key` tells phones apart: a short hash of the serial number, never the number itself.
    Phone { key: String, name: String, state: PhoneState },
    /// Totals since the start, sent when they change.
    Traffic { up: u64, down: u64 },
}

impl Event {
    /// One line of JSON, the form the command line prints and the Mac app reads.
    pub fn to_json(&self) -> String {
        match self {
            Event::Phone { key, name, state } => {
                let (state, app) = match state {
                    PhoneState::Found => ("found", None),
                    PhoneState::Asking => ("asking", None),
                    PhoneState::Waiting => ("waiting", None),
                    PhoneState::Sharing { app } => ("sharing", Some(app.as_str())),
                    PhoneState::Gone => ("gone", None),
                };
                serde_json::json!({ "event": "phone", "key": key, "name": name, "state": state, "app": app }).to_string()
            }
            Event::Traffic { up, down } => serde_json::json!({ "event": "traffic", "up": up, "down": down }).to_string(),
        }
    }
}

/// Which phones are shared with.
#[derive(Debug, Clone)]
pub enum Policy {
    Everyone,
    Only(HashSet<String>),
}

impl Policy {
    pub(crate) fn allows(&self, key: &str) -> bool {
        match self {
            Policy::Everyone => true,
            Policy::Only(keys) => keys.contains(key),
        }
    }
}

#[derive(Debug)]
pub enum Command {
    /// Share with this phone from now on, starting now if it is plugged in.
    Allow(String),
    /// Stop sharing with this phone and do not start again.
    Forget(String),
    /// Tell the phones to drop their tunnels and return.
    Stop,
}

type OnEvent = Arc<dyn Fn(Event) + Send + Sync>;

/// What the tasks working on a phone send back to [`run`].
enum Report {
    /// The phone did not take the request to switch.
    SwitchFailed,
    State(State),
    Ended(End),
}

/// Runs until [`Command::Stop`] arrives or the command channel closes.
///
/// Everything that is decided here is decided by [`Ports`]; this function only does what it says
/// on the real ports, and tells it what came of it.
pub async fn run(policy: Policy, on_event: impl Fn(Event) + Send + Sync + 'static, mut commands: mpsc::UnboundedReceiver<Command>) -> io::Result<()> {
    let on_event: OnEvent = Arc::new(on_event);
    let counters = Arc::new(Counters::default());
    let resolver = Arc::new(Resolver::system());

    let mut hotplug = nusb::watch_devices()?;
    let mut ports: Ports<DeviceId> = Ports::new(policy);
    let mut devices: HashMap<DeviceId, DeviceInfo> = HashMap::new();
    let mut links: HashMap<DeviceId, (watch::Sender<bool>, JoinHandle<()>)> = HashMap::new();
    let (reports, mut reported) = mpsc::unbounded_channel::<(DeviceId, Report)>();

    // The byte counters are read once a second, and only while a phone is shared with: with
    // nothing plugged in, this program does not wake up at all.
    let mut counting: Option<JoinHandle<()>> = None;

    let mut initial: Vec<DeviceInfo> = nusb::list_devices().await?.collect();
    loop {
        let event = match initial.pop() {
            Some(device) => Happened::Port(HotplugEvent::Connected(device)),
            None => tokio::select! {
                event = hotplug.next() => match event {
                    Some(event) => Happened::Port(event),
                    None => break,
                },
                command = commands.recv() => match command {
                    Some(Command::Stop) | None => break,
                    Some(command) => Happened::Asked(command),
                },
                Some((id, report)) = reported.recv() => Happened::Reported(id, report),
                _ = until(ports.deadline()) => Happened::Time,
            },
        };
        let now = Instant::now();
        let actions = match event {
            Happened::Port(HotplugEvent::Connected(device)) => {
                let accessory = aoa::is_accessory(&device);
                if !accessory && !aoa::may_be_a_phone(&device) {
                    continue;
                }
                let (id, key, name) = (device.id(), key_of(&device), name_of(&device));
                devices.insert(id, device);
                ports.plugged(id, key, name, accessory, now)
            }
            Happened::Port(HotplugEvent::Disconnected(id)) => {
                devices.remove(&id);
                ports.unplugged(id, now)
            }
            Happened::Asked(Command::Allow(key)) => ports.allow(&key, now),
            Happened::Asked(Command::Forget(key)) => ports.forget(&key),
            Happened::Asked(Command::Stop) => break,
            Happened::Reported(id, Report::SwitchFailed) => ports.switch_failed(id, now),
            Happened::Reported(id, Report::State(state)) => ports.link_state(id, state),
            Happened::Reported(id, Report::Ended(end)) => {
                links.remove(&id);
                ports.link_ended(id, end, now)
            }
            Happened::Time => ports.tick(now),
        };
        for action in actions {
            match action {
                Action::Tell(event) => on_event(event),
                Action::Switch(id) => {
                    let (Some(device), reports) = (devices.get(&id).cloned(), reports.clone()) else { continue };
                    tokio::spawn(async move {
                        if let Err(error) = aoa::switch(&device).await {
                            log::warn!("{} did not take the request to switch: {error}", name_of(&device));
                            let _ = reports.send((id, Report::SwitchFailed));
                        }
                    });
                }
                Action::Open(id) => {
                    let Some(device) = devices.get(&id).cloned() else { continue };
                    let (stop, stopped) = watch::channel(false);
                    let task = tokio::spawn(serve(device, id, counters.clone(), resolver.clone(), reports.clone(), stopped));
                    links.insert(id, (stop, task));
                }
                Action::Close(id) => {
                    if let Some((stop, _)) = links.get(&id) {
                        let _ = stop.send(true);
                    }
                }
            }
        }
        match (links.is_empty(), &counting) {
            (false, None) => counting = Some(tokio::spawn(count(counters.clone(), on_event.clone()))),
            (true, Some(task)) => {
                task.abort();
                counting = None;
            }
            _ => {}
        }
    }

    // The phones are told to drop their tunnels before this returns.
    for (stop, _) in links.values() {
        let _ = stop.send(true);
    }
    for (_, task) in links.into_values() {
        let _ = tokio::time::timeout(Duration::from_secs(1), task).await;
    }
    if let Some(task) = counting {
        task.abort();
    }
    Ok(())
}

/// Reports the byte counters once a second, when they changed.
async fn count(counters: Arc<Counters>, on_event: OnEvent) {
    let mut last = (counters.up.load(Ordering::Relaxed), counters.down.load(Ordering::Relaxed));
    loop {
        tokio::time::sleep(Duration::from_secs(1)).await;
        let now = (counters.up.load(Ordering::Relaxed), counters.down.load(Ordering::Relaxed));
        if now != last {
            last = now;
            on_event(Event::Traffic { up: now.0, down: now.1 });
        }
    }
}

/// What [`run`] reacts to.
enum Happened {
    Port(HotplugEvent),
    Asked(Command),
    Reported(DeviceId, Report),
    Time,
}

/// Resolves at `deadline`, or never without one.
async fn until(deadline: Option<Instant>) {
    match deadline {
        Some(deadline) => tokio::time::sleep_until(deadline.into()).await,
        None => std::future::pending().await,
    }
}

/// Carries one phone's traffic until it is unplugged or told to stop, and says how it ended.
async fn serve(device: DeviceInfo, id: DeviceId, counters: Arc<Counters>, resolver: Arc<Resolver>, reports: mpsc::UnboundedSender<(DeviceId, Report)>, mut stopped: watch::Receiver<bool>) {
    let name = name_of(&device);
    // The accessory interface can take a moment to be ready after the phone comes back.
    let opening = async {
        for attempt in 1..=10 {
            match aoa::open(&device).await {
                Ok(cable) => return Some(cable),
                Err(error) => {
                    log::warn!("{name}: the accessory does not open (attempt {attempt}): {error}");
                    tokio::time::sleep(Duration::from_millis(300)).await;
                }
            }
        }
        None
    };
    let cable = tokio::select! {
        cable = opening => cable,
        _ = stopped.changed() => {
            let _ = reports.send((id, Report::Ended(End::Stopped)));
            return;
        }
    };
    let Some((from_phone, to_phone)) = cable else {
        let _ = reports.send((id, Report::Ended(End::Unopened)));
        return;
    };
    log::info!("{name}: in accessory mode, cable open");

    let report = {
        let (reports, name) = (reports.clone(), name.clone());
        move |state: State| {
            log::info!("{name}: {state:?}");
            let _ = reports.send((id, Report::State(state)));
        }
    };
    let mut link = Link::start(from_phone, to_phone, counters, resolver, report);
    let end = tokio::select! {
        error = link.ended() => {
            log::info!("{name}: the cable closed: {error}");
            End::Closed
        }
        _ = stopped.changed() => {
            link.stop().await;
            End::Stopped
        }
    };
    let _ = reports.send((id, Report::Ended(end)));
}

/// For tests: an emulator has no USB port, so its app reaches the core over TCP on this computer
/// (see [`crate::cable::tcp`]). Each connection is a phone. Never used by the apps.
pub async fn listen(port: u16, on_event: impl Fn(Event) + Send + Sync + 'static) -> io::Result<()> {
    let on_event: OnEvent = Arc::new(on_event);
    let counters = Arc::new(Counters::default());
    let resolver = Arc::new(Resolver::system());
    let listener = tokio::net::TcpListener::bind((std::net::Ipv4Addr::LOCALHOST, port)).await?;
    tokio::spawn({
        let (counters, on_event) = (counters.clone(), on_event.clone());
        async move {
            loop {
                tokio::time::sleep(Duration::from_secs(1)).await;
                on_event(Event::Traffic { up: counters.up.load(Ordering::Relaxed), down: counters.down.load(Ordering::Relaxed) });
            }
        }
    });
    // SIGUSR1 makes every link forget its session ([`Link::amnesia`]).
    let (forget, _) = tokio::sync::broadcast::channel::<()>(1);
    #[cfg(unix)]
    tokio::spawn({
        let forget = forget.clone();
        async move {
            let Ok(mut asked) = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::user_defined1()) else { return };
            while asked.recv().await.is_some() {
                let _ = forget.send(());
            }
        }
    });
    loop {
        let (stream, _) = listener.accept().await?;
        let (from_phone, to_phone) = crate::cable::tcp(stream);
        let (counters, resolver, on_event) = (counters.clone(), resolver.clone(), on_event.clone());
        let mut forget = forget.subscribe();
        tokio::spawn(async move {
            let report = {
                let on_event = on_event.clone();
                move |state: State| {
                    let state = match state {
                        State::Waiting => PhoneState::Waiting,
                        State::Sharing { app } => PhoneState::Sharing { app },
                    };
                    on_event(Event::Phone { key: "test".into(), name: "Test phone".into(), state });
                }
            };
            let mut link = Link::start(from_phone, to_phone, counters, resolver, report);
            let amnesia = link.amnesia();
            loop {
                tokio::select! {
                    _ = link.ended() => break,
                    Ok(()) = forget.recv() => amnesia.store(true, Ordering::Relaxed),
                }
            }
            on_event(Event::Phone { key: "test".into(), name: "Test phone".into(), state: PhoneState::Gone });
        });
    }
}

/// Tells phones apart without keeping their serial number: a short hash of it. The app stores the
/// keys of the phones it shares with, so nothing that identifies a phone elsewhere is written down.
fn key_of(device: &DeviceInfo) -> String {
    match device.serial_number() {
        Some(serial) if !serial.is_empty() => key_from(serial),
        _ => key_from(&format!("{}-{:?}", device.bus_id(), device.port_chain())),
    }
}

/// FNV-1a, 64 bits: stable across versions and platforms, which the standard hasher is not.
fn key_from(text: &str) -> String {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for byte in text.bytes() {
        hash ^= u64::from(byte);
        hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
    }
    format!("{hash:016x}")
}

fn name_of(device: &DeviceInfo) -> String {
    device.product_string().filter(|name| !name.is_empty()).unwrap_or("Android phone").to_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn events_are_one_line_of_json() {
        let sharing = Event::Phone { key: "K1".into(), name: "Pixel".into(), state: PhoneState::Sharing { app: "0.1.0".into() } };
        let json: serde_json::Value = serde_json::from_str(&sharing.to_json()).unwrap();
        assert_eq!(json["event"], "phone");
        assert_eq!(json["state"], "sharing");
        assert_eq!(json["app"], "0.1.0");
        assert!(!sharing.to_json().contains('\n'));

        let traffic: serde_json::Value = serde_json::from_str(&Event::Traffic { up: 3, down: 9 }.to_json()).unwrap();
        assert_eq!((traffic["up"].as_u64(), traffic["down"].as_u64()), (Some(3), Some(9)));
    }

    #[test]
    fn keys_are_stable_and_do_not_show_the_serial() {
        assert_eq!(key_from(""), "cbf29ce484222325");
        assert_eq!(key_from("a"), "af63dc4c8601ec8c");
        assert_eq!(key_from("51081FDAP000AB"), key_from("51081FDAP000AB"));
        assert_ne!(key_from("51081FDAP000AB"), key_from("51081FDAP000AC"));
        assert!(!key_from("51081FDAP000AB").contains("51081"));
    }

    #[test]
    fn the_policy_decides_who_is_shared_with() {
        assert!(Policy::Everyone.allows("anything"));
        let only = Policy::Only(HashSet::from(["K1".to_owned()]));
        assert!(only.allows("K1"));
        assert!(!only.allows("K2"));
    }
}
