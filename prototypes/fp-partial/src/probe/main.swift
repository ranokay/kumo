// PROTOTYPE, throwaway probe, not sandboxed: looks at a Drive's file the way a POSIX reader does.
//   probe stat <path>...                 size, bytes allocated on disk, and whether the file is dataless
//   probe ranges <path>                  the extents on disk (SEEK_DATA/SEEK_HOLE), without downloading anything
//   probe read <path> <offset> <length>  one pread, timed, which downloads what it touches
import Darwin
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())
let SF_DATALESS: UInt32 = 0x4000_0000

func mib(_ bytes: Int64) -> String { String(format: "%.2f MiB", Double(bytes) / 1_048_576) }
func fail(_ what: String) -> Never { print("\(what): errno \(errno) \(String(cString: strerror(errno)))"); exit(1) }

/// Turns downloading off for this process, so looking never fetches anything.
func noMaterialize() {
    if setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) != 0 { fail("setiopolicy_np") }
}

switch (args.first, args.count) {
case ("stat", _) where args.count >= 2:
    noMaterialize()
    for p in args.dropFirst() {
        var st = stat()
        if lstat(p, &st) != 0 { print("\(p): errno \(errno) \(String(cString: strerror(errno)))"); continue }
        let dataless = st.st_flags & SF_DATALESS != 0
        print("\((p as NSString).lastPathComponent): size \(mib(st.st_size)) allocated \(mib(st.st_blocks * 512)) flags 0x\(String(st.st_flags, radix: 16))\(dataless ? " dataless" : "")")
    }
case ("ranges", 2):
    noMaterialize()
    let fd = open(args[1], O_RDONLY)
    if fd < 0 { fail("open") }
    var st = stat()
    fstat(fd, &st)
    var pos: off_t = 0
    var extents: [String] = []
    var total: Int64 = 0
    while pos < st.st_size {
        let data = lseek(fd, pos, SEEK_DATA)
        if data < 0 { if errno == ENXIO { break }; fail("SEEK_DATA at \(pos)") }
        var hole = lseek(fd, data, SEEK_HOLE)
        if hole < 0 { hole = st.st_size }
        extents.append("\(mib(data))–\(mib(hole))")
        total += hole - data
        pos = hole
    }
    print("\((args[1] as NSString).lastPathComponent): \(extents.count) extents, \(mib(total)) of \(mib(st.st_size)) on disk: \(extents.joined(separator: ", "))")
case ("read", 4):
    let fd = open(args[1], O_RDONLY)
    if fd < 0 { fail("open") }
    let offset = off_t(args[2]) ?? 0, length = Int(args[3]) ?? 0
    var buf = [UInt8](repeating: 0, count: length)
    let start = Date()
    let n = pread(fd, &buf, length, offset)
    let took = Int(Date().timeIntervalSince(start) * 1000)
    if n < 0 { print("pread \(offset)+\(length): errno \(errno) \(String(cString: strerror(errno))) after \(took) ms"); exit(1) }
    print("pread \(offset)+\(length): \(n) bytes after \(took) ms")
default:
    print("usage: probe stat <path>... | ranges <path> | read <path> <offset> <length>")
    exit(2)
}
