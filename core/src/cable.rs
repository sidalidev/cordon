//! The pipe to the app on the phone, one transfer at a time.
//!
//! On a real phone it is the USB accessory. An emulator has no USB port, so the tests use a TCP
//! connection that keeps the same transfer boundaries (tools/e2e.sh).

use crate::frame;
use nusb::{
    Endpoint, Interface,
    transfer::{Buffer, Bulk, In, Out},
};
use std::{future::Future, io};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{
        TcpStream,
        tcp::{OwnedReadHalf, OwnedWriteHalf},
    },
    sync::mpsc,
};

pub trait CableIn: Send + 'static {
    /// The next transfer from the phone. Dropping the future loses nothing.
    fn read(&mut self) -> impl Future<Output = io::Result<Vec<u8>>> + Send;
}

pub trait CableOut: Send + 'static {
    /// Queues a transfer for the phone, waiting for room when too many are on their way. A
    /// failure of the cable shows on a later call.
    fn write(&mut self, transfer: Vec<u8>) -> impl Future<Output = io::Result<()>> + Send;

    /// Whether the phone is still taking an earlier transfer.
    fn busy(&mut self) -> impl Future<Output = io::Result<bool>> + Send;

    /// Resolves when the phone has taken one more transfer. Never, when none is on its way.
    fn freed(&mut self) -> impl Future<Output = io::Result<()>> + Send;
}

/// Reads kept pending on the USB cable.
const PENDING_READS: usize = 4;

pub struct UsbIn {
    endpoint: Endpoint<Bulk, In>,
    // Kept so the claim on the interface lasts as long as the endpoint.
    _interface: Interface,
}

impl UsbIn {
    pub fn new(mut endpoint: Endpoint<Bulk, In>, interface: Interface) -> Self {
        for _ in 0..PENDING_READS {
            endpoint.submit(Buffer::new(frame::TRANSFER_SIZE));
        }
        Self { endpoint, _interface: interface }
    }
}

impl CableIn for UsbIn {
    async fn read(&mut self) -> io::Result<Vec<u8>> {
        let completion = self.endpoint.next_complete().await;
        completion.status?;
        let transfer = completion.buffer[..completion.actual_len].to_vec();
        let mut buffer = completion.buffer;
        buffer.clear();
        self.endpoint.submit(buffer);
        Ok(transfer)
    }
}

/// Transfers on their way to the phone at once. The next one leaves as soon as the phone has
/// taken the previous one, without a round trip through this program in between.
const IN_FLIGHT: usize = 4;

pub struct UsbOut(pub Endpoint<Bulk, Out>);

impl CableOut for UsbOut {
    async fn write(&mut self, transfer: Vec<u8>) -> io::Result<()> {
        while self.0.pending() >= IN_FLIGHT {
            self.0.next_complete().await.status?;
        }
        self.0.submit(transfer.into());
        Ok(())
    }

    async fn busy(&mut self) -> io::Result<bool> {
        // Transfers the phone has taken since the last look are counted out first.
        while self.0.pending() > 0 {
            match futures_lite::future::poll_once(self.0.next_complete()).await {
                Some(completion) => completion.status?,
                None => return Ok(true),
            }
        }
        Ok(false)
    }

    async fn freed(&mut self) -> io::Result<()> {
        if self.0.pending() == 0 {
            return std::future::pending().await;
        }
        Ok(self.0.next_complete().await.status?)
    }
}

/// The test cable: each transfer is a 4-byte big-endian length followed by its bytes.
pub fn tcp(stream: TcpStream) -> (TcpIn, TcpOut) {
    let (read, write) = stream.into_split();
    let (transfers, receiver) = mpsc::channel(4);
    tokio::spawn(async move {
        let mut read = read;
        loop {
            let transfer = read_transfer(&mut read).await;
            let failed = transfer.is_err();
            if transfers.send(transfer).await.is_err() || failed {
                return;
            }
        }
    });
    (TcpIn(receiver), TcpOut(write))
}

async fn read_transfer(read: &mut OwnedReadHalf) -> io::Result<Vec<u8>> {
    let length = read.read_u32().await? as usize;
    if length > frame::TRANSFER_SIZE {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "transfer too long"));
    }
    let mut transfer = vec![0; length];
    read.read_exact(&mut transfer).await?;
    Ok(transfer)
}

pub struct TcpIn(mpsc::Receiver<io::Result<Vec<u8>>>);

impl CableIn for TcpIn {
    async fn read(&mut self) -> io::Result<Vec<u8>> {
        self.0.recv().await.unwrap_or_else(|| Err(io::ErrorKind::UnexpectedEof.into()))
    }
}

pub struct TcpOut(OwnedWriteHalf);

impl CableOut for TcpOut {
    async fn write(&mut self, transfer: Vec<u8>) -> io::Result<()> {
        self.0.write_u32(transfer.len() as u32).await?;
        self.0.write_all(&transfer).await
    }

    async fn busy(&mut self) -> io::Result<bool> {
        Ok(false)
    }

    async fn freed(&mut self) -> io::Result<()> {
        std::future::pending().await
    }
}
