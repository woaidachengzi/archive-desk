mod reader;

use reader::{Kind, Reader};
use std::ffi::{CString, OsString};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::os::unix::{ffi::OsStrExt, fs::OpenOptionsExt};
use std::path::{Component, Path, PathBuf};
use zip::write::SimpleFileOptions;

fn main() {
    if let Err(error) = run() {
        eprintln!("{error}");
        std::process::exit(1);
    }
}

fn run() -> Result<(), Box<dyn std::error::Error>> {
    let mut args = std::env::args_os().skip(1);
    let operation = args.next().unwrap_or_default();
    let input = PathBuf::from(args.next().ok_or("缺少文件路径")?);
    match operation.to_str() {
        Some("list") if args.len() == 0 => list(&input)?,
        Some("extract-here") | Some("extract-folder") | Some("extract-to") => {
            let destination = match operation.to_str() {
                Some("extract-folder") => Destination::New(sibling(&input, false)?),
                Some("extract-here") => Destination::Existing(parent(&input)?.to_path_buf()),
                _ => Destination::Existing(PathBuf::from(args.next().ok_or("缺少解压目录")?)),
            };
            let selected = args.map(PathBuf::from).collect::<Vec<_>>();
            extract(&input, destination, &selected)?;
        }
        Some("zip") => {
            let inputs = std::iter::once(input)
                .chain(args.map(PathBuf::from))
                .collect::<Vec<_>>();
            create_zip(&inputs)?;
        }
        _ => return Err("未知操作".into()),
    }
    Ok(())
}

#[derive(serde::Serialize)]
struct ArchiveItem {
    path: String,
    size: u64,
    kind: Kind,
}

fn list(input: &Path) -> Result<(), Box<dyn std::error::Error>> {
    let mut reader = Reader::open(input)?;
    let mut entries = Vec::new();
    while let Some(header) = reader.next()? {
        if let Ok(path) = entry_path(&header.name)
            && !path.as_os_str().is_empty()
        {
            entries.push(ArchiveItem {
                path: path.to_string_lossy().into_owned(),
                size: header.size,
                kind: header.kind,
            });
        }
        reader.skip()?;
    }
    serde_json::to_writer(io::stdout().lock(), &entries)?;
    Ok(())
}

enum Destination {
    Existing(PathBuf),
    New(PathBuf),
}

fn extract(input: &Path, destination: Destination, selected: &[PathBuf]) -> io::Result<()> {
    let base = match &destination {
        Destination::Existing(path) => path,
        Destination::New(path) => parent(path)?,
    };
    let staging = tempfile::Builder::new()
        .prefix(".archive-desk-")
        .tempdir_in(base)?;
    let staged = staging.path().join("contents");
    fs::create_dir(&staged)?;
    let mut reader = Reader::open(input)?;
    let mut matched = selected.is_empty();
    while let Some(header) = reader.next()? {
        let relative = entry_path(&header.name)?;
        if relative.as_os_str().is_empty()
            || (!selected.is_empty() && !selected.iter().any(|path| relative.starts_with(path)))
        {
            reader.skip()?;
            continue;
        }
        matched = true;
        let output = staged.join(relative);
        match header.kind {
            Kind::Directory => {
                fs::create_dir_all(&output)?;
                reader.skip()?;
            }
            Kind::File => {
                fs::create_dir_all(parent(&output)?)?;
                let mut file = OpenOptions::new()
                    .write(true)
                    .create_new(true)
                    .open(output)?;
                io::copy(&mut reader, &mut file)?;
                file.flush()?;
            }
            Kind::Unsupported => {
                return Err(io::Error::other(format!(
                    "压缩包包含链接或特殊文件：{}",
                    header.name
                )));
            }
        }
    }
    if !matched {
        return Err(io::Error::other("所选文件已不在压缩包中"));
    }
    match destination {
        Destination::New(path) => publish(&staged, &path),
        Destination::Existing(path) => publish_contents(&staged, &path),
    }
}

fn entry_path(name: &str) -> io::Result<PathBuf> {
    let mut result = PathBuf::new();
    let name = name.replace('\\', "/");
    for component in Path::new(&name).components() {
        match component {
            Component::Normal(part) if !part.as_bytes().contains(&b':') => result.push(part),
            Component::CurDir => {}
            _ => return Err(io::Error::other(format!("压缩包包含无效路径：{name}"))),
        }
    }
    Ok(result)
}

fn publish_contents(staged: &Path, destination: &Path) -> io::Result<()> {
    let mut items = fs::read_dir(staged)?.collect::<io::Result<Vec<_>>>()?;
    items.sort_unstable_by_key(|item| item.file_name());
    for item in &items {
        let target = destination.join(item.file_name());
        match target.symlink_metadata() {
            Ok(_) => return Err(conflict(&target)),
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(error),
        }
    }
    for (index, item) in items.iter().enumerate() {
        let target = destination.join(item.file_name());
        if let Err(error) = publish(&item.path(), &target) {
            let rollback_failed = items[..index].iter().fold(false, |failed, moved| {
                publish(&destination.join(moved.file_name()), &moved.path()).is_err() || failed
            });
            if rollback_failed {
                return Err(io::Error::other(format!(
                    "{error}。部分文件已解压，请检查目标目录"
                )));
            }
            return Err(error);
        }
    }
    Ok(())
}

fn publish(source: &Path, destination: &Path) -> io::Result<()> {
    let from = CString::new(source.as_os_str().as_bytes())?;
    let to = CString::new(destination.as_os_str().as_bytes())?;
    // Both C strings are live through the call. RENAME_EXCL protects existing outputs.
    if unsafe { libc::renamex_np(from.as_ptr(), to.as_ptr(), libc::RENAME_EXCL) } == 0 {
        return Ok(());
    }
    let error = io::Error::last_os_error();
    if error.kind() == io::ErrorKind::AlreadyExists {
        return Err(conflict(destination));
    }
    Err(error)
}

fn conflict(path: &Path) -> io::Error {
    io::Error::new(
        io::ErrorKind::AlreadyExists,
        format!(
            "目标已存在：{}。请改用其他目录或移走同名文件",
            path.display()
        ),
    )
}

fn create_zip(inputs: &[PathBuf]) -> Result<(), Box<dyn std::error::Error>> {
    let first = &inputs[0];
    let directory = parent(first)?;
    let output = if inputs.len() == 1 {
        sibling(first, true)?
    } else {
        directory.join("归档.zip")
    };
    let mut temp = tempfile::NamedTempFile::new_in(directory)?;
    let options = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
    let mut writer = zip::ZipWriter::new(temp.as_file_mut());
    for input in inputs {
        if parent(input)? != directory {
            return Err("请选择同一个文件夹内的文件".into());
        }
        let name = input
            .file_name()
            .and_then(|name| name.to_str())
            .ok_or("无法读取文件名")?;
        add_input(&mut writer, input, name, options)?;
    }
    writer.finish()?.sync_all()?;
    temp.persist_noclobber(&output).map_err(|error| {
        if error.error.kind() == io::ErrorKind::AlreadyExists {
            return conflict(&output);
        }
        error.error
    })?;
    Ok(())
}

fn add_input(
    writer: &mut zip::ZipWriter<&mut File>,
    path: &Path,
    name: &str,
    options: SimpleFileOptions,
) -> Result<(), Box<dyn std::error::Error>> {
    entry_path(name)?;
    if name.contains('\\') {
        return Err(format!("文件名包含不支持的字符：{name}").into());
    }
    let metadata = path.symlink_metadata()?;
    if metadata.is_dir() {
        writer.add_directory(format!("{name}/"), options)?;
        let mut children = fs::read_dir(path)?.collect::<io::Result<Vec<_>>>()?;
        children.sort_unstable_by_key(|child| child.file_name());
        for child in children {
            let child_name = child.file_name();
            let child_name = child_name.to_str().ok_or("无法读取文件名")?;
            add_input(
                writer,
                &child.path(),
                &format!("{name}/{child_name}"),
                options,
            )?;
        }
    } else if metadata.is_file() {
        writer.start_file(name, options.large_file(metadata.len() > u32::MAX.into()))?;
        let mut file = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW)
            .open(path)?;
        io::copy(&mut file, writer)?;
    } else {
        return Err(format!("无法压缩链接或特殊文件：{}", path.display()).into());
    }
    Ok(())
}

fn sibling(input: &Path, zip: bool) -> io::Result<PathBuf> {
    let mut name = if zip {
        input.file_name()
    } else {
        input.file_stem()
    }
    .ok_or_else(|| io::Error::other("无法读取文件名"))
    .map(OsString::from)?;
    if zip {
        name.push(".zip");
    } else if input.extension().is_none() || name == input.file_name().unwrap_or_default() {
        name.push("（已解压）");
    }
    Ok(parent(input)?.join(name))
}

fn parent(path: &Path) -> io::Result<&Path> {
    path.parent()
        .map(|parent| {
            if parent.as_os_str().is_empty() {
                Path::new(".")
            } else {
                parent
            }
        })
        .ok_or_else(|| io::Error::other("无法确定所在目录"))
}
