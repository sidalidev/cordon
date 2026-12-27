//! Command line front end. The Mac app uses the library directly; this is for Linux, for tests
//! and for whoever prefers a terminal.

use cordon_core::host::{self, Command, Policy};
use nusb::MaybeFuture;
use std::{collections::HashSet, io::Write, process::ExitCode};
use tokio::sync::mpsc;

const USAGE: &str = "\
Shares this computer's Internet connection with an Android phone over the USB cable.

Usage:
  cordon run [--only KEY]... [--verbose]   Share with the phones plugged in, or only with those
                                           named. Prints one JSON event per line; KEY is the key
                                           of a phone as those events give it.
  cordon phones                            List the plugged-in phones that can be shared with.
  cordon --version
";

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    cordon_core::trace::start_if_asked();
    match args.first().map(String::as_str) {
        Some("run") => run(&args[1..]),
        Some("phones") => phones(),
        // For tests: the emulator's app reaches the core over TCP (tools/e2e.sh).
        Some("test-listen") => test_listen(args.get(1)),
        Some("--version") => {
            println!("cordon {}", env!("CARGO_PKG_VERSION"));
            ExitCode::SUCCESS
        }
        _ => {
            print!("{USAGE}");
            ExitCode::from(2)
        }
    }
}

fn run(args: &[String]) -> ExitCode {
    let mut only = HashSet::new();
    let mut verbose = false;
    let mut args = args.iter();
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--only" => match args.next() {
                Some(key) => {
                    only.insert(key.clone());
                }
                None => {
                    eprintln!("--only needs the key of a phone");
                    return ExitCode::from(2);
                }
            },
            "--verbose" => verbose = true,
            other => {
                eprintln!("unknown option {other}");
                return ExitCode::from(2);
            }
        }
    }
    if verbose {
        cordon_core::trace::start(log::LevelFilter::Debug);
    }
    let policy = if only.is_empty() { Policy::Everyone } else { Policy::Only(only) };

    let runtime = match tokio::runtime::Builder::new_multi_thread().enable_all().build() {
        Ok(runtime) => runtime,
        Err(error) => {
            eprintln!("cannot start: {error}");
            return ExitCode::FAILURE;
        }
    };
    let result = runtime.block_on(async {
        let (commands, receiver) = mpsc::unbounded_channel();
        tokio::spawn(async move {
            let mut terminate = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate()).expect("signal handler");
            tokio::select! {
                _ = tokio::signal::ctrl_c() => {}
                _ = terminate.recv() => {}
            }
            let _ = commands.send(Command::Stop);
        });
        host::run(policy, print, receiver).await
    });
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("stopped: {error}");
            ExitCode::FAILURE
        }
    }
}

fn test_listen(port: Option<&String>) -> ExitCode {
    let Some(port) = port.and_then(|port| port.parse::<u16>().ok()) else {
        eprintln!("test-listen needs a port");
        return ExitCode::from(2);
    };
    let runtime = tokio::runtime::Builder::new_multi_thread().enable_all().build().expect("runtime");
    match runtime.block_on(host::listen(port, print)) {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("stopped: {error}");
            ExitCode::FAILURE
        }
    }
}

fn print(event: host::Event) {
    let mut out = std::io::stdout().lock();
    let _ = writeln!(out, "{}", event.to_json());
    let _ = out.flush();
}

fn phones() -> ExitCode {
    let devices = match nusb::list_devices().wait() {
        Ok(devices) => devices,
        Err(error) => {
            eprintln!("cannot list USB devices: {error}");
            return ExitCode::FAILURE;
        }
    };
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().expect("runtime");
    let mut found = false;
    for device in devices {
        let name = device.product_string().unwrap_or("Android phone").to_owned();
        if cordon_core::aoa::is_accessory(&device) {
            println!("{name}: already in accessory mode");
            found = true;
        } else if cordon_core::aoa::may_be_a_phone(&device) {
            match runtime.block_on(cordon_core::aoa::protocol(&device)) {
                Some(version) => println!("{name}: ready (accessory protocol {version})"),
                None => println!("{name}: does not answer (locked, or not an Android phone)"),
            }
            found = true;
        }
    }
    if !found {
        println!("No phone found. Plug it in and unlock it.");
    }
    ExitCode::SUCCESS
}
