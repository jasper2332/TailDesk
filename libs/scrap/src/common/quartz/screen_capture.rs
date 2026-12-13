use std::{ffi::c_void, io, mem::MaybeUninit, ptr::NonNull, slice};

extern "C" {
    fn td_sck_open(display: u32, width: usize, height: usize) -> *mut c_void;
    fn td_sck_next(stream: *mut c_void, out: *mut Frame) -> i32;
    fn td_sck_release(buffer: *mut c_void);
    fn td_sck_close(stream: *mut c_void);
}

pub(super) struct Stream {
    handle: NonNull<c_void>,
    pub(super) width: usize,
    pub(super) height: usize,
}

impl Stream {
    pub(super) fn open(display: u32, width: usize, height: usize) -> Option<Self> {
        let handle = NonNull::new(unsafe { td_sck_open(display, width, height) })?;
        Some(Self { handle, width, height })
    }

    pub(super) fn next(&self) -> io::Result<Frame> {
        let mut frame = MaybeUninit::uninit();
        // Only a successful take transfers ownership of a locked CVPixelBuffer.
        match unsafe { td_sck_next(self.handle.as_ptr(), frame.as_mut_ptr()) } {
            1 => Ok(unsafe { frame.assume_init() }),
            0 => Err(io::ErrorKind::WouldBlock.into()),
            _ => Err(io::ErrorKind::ConnectionReset.into()),
        }
    }
}

impl Drop for Stream {
    fn drop(&mut self) {
        unsafe { td_sck_close(self.handle.as_ptr()) };
    }
}

#[repr(C)]
pub(super) struct Frame {
    buffer: *mut c_void,
    pixels: *const u8,
    pub(super) stride: usize,
    len: usize,
}

impl Frame {
    pub(super) fn data(&self) -> &[u8] {
        // The native producer checks dimensions and stride before handing off.
        // Holding this frame keeps the pixel buffer locked and retained.
        unsafe { slice::from_raw_parts(self.pixels, self.len) }
    }
}

impl Drop for Frame {
    fn drop(&mut self) {
        unsafe { td_sck_release(self.buffer) };
    }
}
