use crate::{quartz, Frame, Pixfmt};
use std::marker::PhantomData;
use std::sync::{Arc, Mutex, TryLockError};
use std::{io, mem};

#[cfg(all(feature = "tailnet", feature = "screencapturekit"))]
mod screen_capture;

enum Source {
    Quartz(quartz::Capturer),
    #[cfg(all(feature = "tailnet", feature = "screencapturekit"))]
    ScreenCaptureKit(screen_capture::Stream),
}

pub struct Capturer {
    inner: Source,
    frame: Arc<Mutex<Option<quartz::Frame>>>,
    saved_raw_data: Vec<u8>, // for faster compare and copy
}

impl Capturer {
    pub fn new(display: Display) -> io::Result<Capturer> {
        let frame = Arc::new(Mutex::new(None));

        #[cfg(all(feature = "tailnet", feature = "screencapturekit"))]
        if let Some(stream) = screen_capture::Stream::open(
            display.0.id(),
            display.width(),
            display.height(),
        ) {
            return Ok(Capturer {
                inner: Source::ScreenCaptureKit(stream),
                frame,
                saved_raw_data: Vec::new(),
            });
        }

        let f = frame.clone();
        let inner = quartz::Capturer::new(
            display.0,
            display.width(),
            display.height(),
            quartz::PixelFormat::Argb8888,
            Default::default(),
            move |inner| {
                if let Ok(mut f) = f.lock() {
                    *f = Some(inner);
                }
            },
        )
        .map_err(|_| io::Error::from(io::ErrorKind::Other))?;

        Ok(Capturer {
            inner: Source::Quartz(inner),
            frame,
            saved_raw_data: Vec::new(),
        })
    }

    pub fn width(&self) -> usize {
        match &self.inner {
            Source::Quartz(q) => q.width(),
            #[cfg(all(feature = "tailnet", feature = "screencapturekit"))]
            Source::ScreenCaptureKit(s) => s.width,
        }
    }

    pub fn height(&self) -> usize {
        match &self.inner {
            Source::Quartz(q) => q.height(),
            #[cfg(all(feature = "tailnet", feature = "screencapturekit"))]
            Source::ScreenCaptureKit(s) => s.height,
        }
    }
}

impl crate::TraitCapturer for Capturer {
    fn frame<'a>(&'a mut self, _timeout_ms: std::time::Duration) -> io::Result<Frame<'a>> {
        #[cfg(all(feature = "tailnet", feature = "screencapturekit"))]
        if let Source::ScreenCaptureKit(stream) = &self.inner {
            return Ok(Frame::PixelBuffer(PixelBuffer {
                frame: Storage::ScreenCaptureKit(stream.next()?),
                data: PhantomData,
                width: stream.width,
                height: stream.height,
            }));
        }

        match self.frame.try_lock() {
            Ok(mut handle) => {
                let mut frame = None;
                mem::swap(&mut frame, &mut handle);
                // Let the callback replace its single pending frame while the
                // consumer is comparing and converting the current IOSurface.
                #[cfg(feature = "tailnet")]
                drop(handle);

                match frame {
                    Some(mut frame) => {
                        crate::would_block_if_equal(&mut self.saved_raw_data, frame.inner())?;
                        frame.surface_to_bgra(self.height());
                        Ok(Frame::PixelBuffer(PixelBuffer {
                            frame: Storage::Quartz(frame),
                            data: PhantomData,
                            width: self.width(),
                            height: self.height(),
                        }))
                    }

                    None => Err(io::ErrorKind::WouldBlock.into()),
                }
            }

            Err(TryLockError::WouldBlock) => Err(io::ErrorKind::WouldBlock.into()),

            Err(TryLockError::Poisoned(..)) => Err(io::ErrorKind::Other.into()),
        }
    }
}

enum Storage {
    Quartz(quartz::Frame),
    #[cfg(all(feature = "tailnet", feature = "screencapturekit"))]
    ScreenCaptureKit(screen_capture::Frame),
}

pub struct PixelBuffer<'a> {
    frame: Storage,
    data: PhantomData<&'a [u8]>,
    width: usize,
    height: usize,
}

impl<'a> crate::TraitPixelBuffer for PixelBuffer<'a> {
    fn data(&self) -> &[u8] {
        match &self.frame {
            Storage::Quartz(frame) => frame,
            #[cfg(all(feature = "tailnet", feature = "screencapturekit"))]
            Storage::ScreenCaptureKit(frame) => frame.data(),
        }
    }

    fn width(&self) -> usize {
        self.width
    }

    fn height(&self) -> usize {
        self.height
    }

    fn stride(&self) -> Vec<usize> {
        vec![match &self.frame {
            Storage::Quartz(frame) => frame.stride(),
            #[cfg(all(feature = "tailnet", feature = "screencapturekit"))]
            Storage::ScreenCaptureKit(frame) => frame.stride,
        }]
    }

    fn pixfmt(&self) -> Pixfmt {
        Pixfmt::BGRA
    }
}

pub struct Display(quartz::Display);

impl Display {
    pub fn primary() -> io::Result<Display> {
        Ok(Display(quartz::Display::primary()))
    }

    pub fn all() -> io::Result<Vec<Display>> {
        Ok(quartz::Display::online()
            .map_err(|_| io::Error::from(io::ErrorKind::Other))?
            .into_iter()
            .map(Display)
            .collect())
    }

    pub fn width(&self) -> usize {
        self.0.width()
    }

    pub fn height(&self) -> usize {
        self.0.height()
    }

    pub fn scale(&self) -> f64 {
        self.0.scale()
    }

    pub fn name(&self) -> String {
        self.0.id().to_string()
    }

    pub fn is_online(&self) -> bool {
        self.0.is_online()
    }

    pub fn origin(&self) -> (i32, i32) {
        let o = self.0.bounds().origin;
        (o.x as _, o.y as _)
    }

    pub fn is_primary(&self) -> bool {
        self.0.is_primary()
    }
}
