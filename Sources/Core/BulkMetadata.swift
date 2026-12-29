import Darwin
import Foundation

extension Directory {
    struct Entry {
        let name: String
        let info: stat
        let unique: Int64?
    }

    // Darwin returns a length-prefixed, 4-byte packed record for each entry.
    // Only decode a layout whose returned attribute masks match the request.
    // A different filesystem or an unsupported attribute falls back to stat.
    func entries() throws -> [Entry] {
        let capacity = 32 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 8)
        defer { buffer.deallocate() }
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr =
            UInt32(ATTR_CMN_RETURNED_ATTRS)
            | UInt32(
                ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_CHGTIME | ATTR_CMN_FLAGS
                    | ATTR_CMN_FILEID)
        request.fileattr = UInt32(ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE)
        request.forkattr = UInt32(ATTR_CMNEXT_PRIVATESIZE)
        var result: [Entry] = []
        while !Task.isCancelled {
            let count = getattrlistbulk(fd, &request, buffer, capacity, UInt64(FSOPT_ATTR_CMN_EXTENDED))
            if count == 0 { return result }
            if count < 0 {
                if errno == ENOTSUP || errno == EINVAL { return try individualEntries() }
                throw Failure.denied
            }
            var offset = 0
            for _ in 0..<count {
                guard offset <= capacity - 4 else { throw Failure.denied }
                let record = buffer.advanced(by: offset)
                let length = Int(record.loadUnaligned(as: UInt32.self))
                guard length >= 84, length <= capacity - offset else { throw Failure.denied }
                let mask = record.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
                guard mask.commonattr == request.commonattr else { return try individualEntries() }
                let nameRef = record.loadUnaligned(fromByteOffset: 24, as: attrreference_t.self)
                let start = 24 + Int(nameRef.attr_dataoffset)
                let size = Int(nameRef.attr_length)
                guard start >= 84, size > 1, start + size <= length else { throw Failure.denied }
                let bytes = UnsafeRawBufferPointer(start: record.advanced(by: start), count: size - 1)
                guard let name = String(bytes: bytes, encoding: .utf8), !name.contains("/"),
                    name != ".", name != "..", !name.utf8.contains(0)
                else { throw Failure.protected }
                let kind = record.loadUnaligned(fromByteOffset: 36, as: UInt32.self)
                if kind == 1, mask.fileattr == request.fileattr, start >= 104 {
                    var s = stat()
                    s.st_mode = S_IFREG
                    s.st_dev = record.loadUnaligned(fromByteOffset: 32, as: dev_t.self)
                    s.st_mtimespec = record.loadUnaligned(fromByteOffset: 40, as: timespec.self)
                    s.st_ctimespec = record.loadUnaligned(fromByteOffset: 56, as: timespec.self)
                    s.st_flags = record.loadUnaligned(fromByteOffset: 72, as: UInt32.self)
                    s.st_ino = record.loadUnaligned(fromByteOffset: 76, as: ino_t.self)
                    s.st_nlink = nlink_t(clamping: record.loadUnaligned(fromByteOffset: 84, as: UInt32.self))
                    s.st_size = record.loadUnaligned(fromByteOffset: 88, as: Int64.self)
                    let allocated = record.loadUnaligned(fromByteOffset: 96, as: Int64.self)
                    guard allocated >= 0, allocated % 512 == 0 else { return try individualEntries() }
                    s.st_blocks = allocated / 512
                    let privateSize =
                        mask.forkattr == request.forkattr && start >= 112
                        ? record.loadUnaligned(fromByteOffset: 104, as: Int64.self) : nil
                    result.append(Entry(name: name, info: s, unique: privateSize))
                } else {
                    // Directories and symbolic links still go through the same
                    // no-follow checks, including device / inode validation.
                    result.append(Entry(name: name, info: try metadata(name), unique: nil))
                }
                offset += length
            }
        }
        throw Failure.cancelled
    }

    private func individualEntries() throws -> [Entry] {
        try names().map { Entry(name: $0, info: try metadata($0), unique: nil) }
    }
}
