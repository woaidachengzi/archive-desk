use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::io::{self, Read};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::ptr::{self, NonNull};

type Archive = c_void;
type Entry = c_void;

#[link(name = "archive")]
unsafe extern "C" {
    fn archive_read_new() -> *mut Archive;
    fn archive_read_free(archive: *mut Archive) -> c_int;
    fn archive_read_support_format_zip(archive: *mut Archive) -> c_int;
    fn archive_read_support_format_7zip(archive: *mut Archive) -> c_int;
    fn archive_read_support_format_rar(archive: *mut Archive) -> c_int;
    fn archive_read_support_format_rar5(archive: *mut Archive) -> c_int;
    fn archive_read_open_filename(
        archive: *mut Archive,
        name: *const c_char,
        block_size: usize,
    ) -> c_int;
    fn archive_read_next_header(archive: *mut Archive, entry: *mut *mut Entry) -> c_int;
    fn archive_read_data(archive: *mut Archive, buf: *mut c_void, size: usize) -> isize;
    fn archive_read_data_skip(archive: *mut Archive) -> c_int;
    fn archive_error_string(archive: *mut Archive) -> *const c_char;
    fn archive_entry_pathname_utf8(entry: *mut Entry) -> *const c_char;
    fn archive_entry_pathname(entry: *mut Entry) -> *const c_char;
    fn archive_entry_filetype(entry: *mut Entry) -> libc::mode_t;
    fn archive_entry_hardlink(entry: *mut Entry) -> *const c_char;
    fn archive_entry_size(entry: *mut Entry) -> i64;
}

#[derive(Clone, Copy, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    File,
    Directory,
    Unsupported,
}

pub struct Header {
    pub name: String,
    pub size: u64,
    pub kind: Kind,
}

pub struct Reader(NonNull<Archive>);

impl Reader {
    pub fn open(path: &Path) -> io::Result<Self> {
        let path = CString::new(path.as_os_str().as_bytes())?;
        // The returned reader belongs to this instance until archive_read_free.
        let raw = NonNull::new(unsafe { archive_read_new() })
            .ok_or_else(|| io::Error::other("无法初始化解压引擎"))?;
        let reader = Self(raw);
        let raw = reader.0.as_ptr();
        unsafe {
            reader.check(archive_read_support_format_zip(raw))?;
            reader.check(archive_read_support_format_7zip(raw))?;
            reader.check(archive_read_support_format_rar(raw))?;
            reader.check(archive_read_support_format_rar5(raw))?;
            reader.check(archive_read_open_filename(raw, path.as_ptr(), 128 * 1024))?;
        }
        Ok(reader)
    }

    pub fn next(&mut self) -> io::Result<Option<Header>> {
        let mut entry = ptr::null_mut();
        // libarchive owns the header. Copy its fields before advancing the reader.
        unsafe {
            let status = archive_read_next_header(self.0.as_ptr(), &mut entry);
            if status == 1 {
                return Ok(None);
            }
            self.check(status)?;
            if entry.is_null() {
                return Err(io::Error::other("压缩包目录读取失败"));
            }
            let mut name = archive_entry_pathname_utf8(entry);
            if name.is_null() {
                name = archive_entry_pathname(entry);
            }
            if name.is_null() {
                return Err(io::Error::other("压缩包条目缺少文件名"));
            }
            let name = CStr::from_ptr(name)
                .to_str()
                .map_err(|_| io::Error::other("压缩包文件名编码不受支持"))?
                .to_owned();
            let kind = match archive_entry_filetype(entry) {
                libc::S_IFDIR => Kind::Directory,
                libc::S_IFREG if archive_entry_hardlink(entry).is_null() => Kind::File,
                _ => Kind::Unsupported,
            };
            Ok(Some(Header {
                name,
                kind,
                size: archive_entry_size(entry).max(0) as u64,
            }))
        }
    }

    pub fn skip(&mut self) -> io::Result<()> {
        self.check(unsafe { archive_read_data_skip(self.0.as_ptr()) })
    }

    fn check(&self, status: c_int) -> io::Result<()> {
        if status == 0 {
            return Ok(());
        }
        Err(self.error())
    }

    fn error(&self) -> io::Error {
        let error = unsafe { archive_error_string(self.0.as_ptr()) };
        if error.is_null() {
            return io::Error::other("读取压缩包失败");
        }
        let message = unsafe { CStr::from_ptr(error) }.to_string_lossy();
        io::Error::other(format!("读取压缩包失败：{message}"))
    }
}

impl Read for Reader {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        let count =
            unsafe { archive_read_data(self.0.as_ptr(), buffer.as_mut_ptr().cast(), buffer.len()) };
        usize::try_from(count).map_err(|_| self.error())
    }
}

impl Drop for Reader {
    fn drop(&mut self) {
        unsafe {
            archive_read_free(self.0.as_ptr());
        }
    }
}
