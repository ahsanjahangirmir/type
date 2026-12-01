import AppKit
import Compression

/// Pictures in Word and RTF exports. AppKit reads `<img>` into attachments but its Word and RTF
/// writers drop every picture, so each one is swapped for a marker before writing and the
/// picture is put back into the file afterwards: a `<w:drawing>` in Word, a `\pict` in RTF.
enum RichTextPictures {
    struct Picture {
        var png: Data
        /// Size on the page, in points.
        var size: CGSize
    }

    private static func marker(_ n: Int) -> String { String(format: "TYPEPICTURE%04dX", n) }

    /// The text with each picture attachment replaced by a marker, and the pictures in order.
    static func mark(_ text: NSAttributedString) -> (NSAttributedString, [Picture]) {
        let out = NSMutableAttributedString(attributedString: text)
        var found: [(NSRange, Picture)] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let attachment = value as? NSTextAttachment, let picture = picture(of: attachment) else { return }
            found.append((range, picture))
        }
        for (n, (range, _)) in found.enumerated().reversed() {
            var attrs = out.attributes(at: range.location, effectiveRange: nil)
            attrs[.attachment] = nil
            out.replaceCharacters(in: range, with: NSAttributedString(string: marker(n), attributes: attrs))
        }
        return (out, found.map(\.1))
    }

    private static func picture(of attachment: NSTextAttachment) -> Picture? {
        let image = attachment.image ?? attachment.fileWrapper?.regularFileContents.flatMap(NSImage.init(data:))
        var png = attachment.fileWrapper?.regularFileContents.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        if png == nil, let tiff = image?.tiffRepresentation { png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) }
        guard let png else { return nil }
        var size = attachment.bounds.size
        if size.width < 1 || size.height < 1 { size = image?.size ?? .zero }
        guard size.width >= 1, size.height >= 1 else { return nil }
        return Picture(png: png, size: size)
    }

    // MARK: RTF

    /// Puts the pictures back into RTF written from marked text.
    static func embed(_ pictures: [Picture], inRTF data: Data) -> Data {
        guard !pictures.isEmpty, var rtf = String(data: data, encoding: .ascii) ?? String(data: data, encoding: .isoLatin1) else { return data }
        for (n, p) in pictures.enumerated() {
            let pixels = NSBitmapImageRep(data: p.png).map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? p.size
            var hex = ""
            hex.reserveCapacity(p.png.count * 2 + p.png.count / 64)
            for (i, byte) in p.png.enumerated() {
                if i > 0, i % 64 == 0 { hex += "\n" }
                hex += String(format: "%02x", byte)
            }
            let pict = "{\\pict\\pngblip\\picw\(Int(pixels.width))\\pich\(Int(pixels.height))"
                + "\\picwgoal\(Int((p.size.width * 20).rounded()))\\pichgoal\(Int((p.size.height * 20).rounded()))\n\(hex)}"
            rtf = rtf.replacingOccurrences(of: marker(n), with: pict)
        }
        return Data(rtf.utf8)
    }

    // MARK: Word

    /// Puts the pictures back into a .docx written from marked text.
    static func embed(_ pictures: [Picture], inDocx data: Data) -> Data {
        guard !pictures.isEmpty, var entries = Zip.read(data),
              let docIndex = entries.firstIndex(where: { $0.name == "word/document.xml" }),
              var document = String(data: entries[docIndex].data, encoding: .utf8) else { return data }
        var relations: [String] = []
        for (n, p) in pictures.enumerated() {
            let id = "rIdTypePicture\(n + 1)", file = "picture\(n + 1).png"
            guard let run = run(containing: marker(n), in: document) else { continue }
            document.replaceSubrange(run, with: "<w:r>\(drawing(p, relation: id, number: n + 1))</w:r>")
            entries.append(Zip.Entry(name: "word/media/\(file)", data: p.png))
            relations.append("<Relationship Id=\"\(id)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"media/\(file)\"/>")
        }
        guard !relations.isEmpty else { return data }
        entries[docIndex].data = Data(document.utf8)

        let relsName = "word/_rels/document.xml.rels"
        if let i = entries.firstIndex(where: { $0.name == relsName }), let rels = String(data: entries[i].data, encoding: .utf8),
           let end = rels.range(of: "</Relationships>", options: .backwards) {
            entries[i].data = Data(rels.replacingCharacters(in: end, with: relations.joined() + "</Relationships>").utf8)
        } else {
            let rels = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
                + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(relations.joined())</Relationships>"
            entries.append(Zip.Entry(name: relsName, data: Data(rels.utf8)))
        }
        if let i = entries.firstIndex(where: { $0.name == "[Content_Types].xml" }), var types = String(data: entries[i].data, encoding: .utf8),
           !types.contains("Extension=\"png\""), let end = types.range(of: "</Types>", options: .backwards) {
            types.replaceSubrange(end, with: "<Default Extension=\"png\" ContentType=\"image/png\"/></Types>")
            entries[i].data = Data(types.utf8)
        }
        return Zip.write(entries)
    }

    /// The whole `<w:r>…</w:r>` run whose text is `marker`.
    private static func run(containing marker: String, in xml: String) -> Range<String.Index>? {
        guard let hit = xml.range(of: marker) else { return nil }
        let before = xml[..<hit.lowerBound]
        let starts = [before.range(of: "<w:r>", options: .backwards), before.range(of: "<w:r ", options: .backwards)].compactMap { $0 }
        guard let start = starts.max(by: { $0.lowerBound < $1.lowerBound }),
              let end = xml.range(of: "</w:r>", range: hit.upperBound..<xml.endIndex) else { return nil }
        return start.lowerBound..<end.upperBound
    }

    private static func drawing(_ p: Picture, relation: String, number: Int) -> String {
        let cx = Int((p.size.width * 12700).rounded()), cy = Int((p.size.height * 12700).rounded())
        return """
        <w:drawing><wp:inline xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" distT="0" distB="0" distL="0" distR="0">\
        <wp:extent cx="\(cx)" cy="\(cy)"/><wp:docPr id="\(number)" name="Picture \(number)" descr="Diagram"/>\
        <wp:cNvGraphicFramePr><a:graphicFrameLocks xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" noChangeAspect="1"/></wp:cNvGraphicFramePr>\
        <a:graphic xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">\
        <pic:pic xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:nvPicPr><pic:cNvPr id="\(number)" name="picture\(number).png"/><pic:cNvPicPr/></pic:nvPicPr>\
        <pic:blipFill><a:blip xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" r:embed="\(relation)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>\
        <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(cx)" cy="\(cy)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>\
        </pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing>
        """
    }
}

/// Just enough ZIP to rewrite a .docx: reads stored and deflated entries, writes deflated ones.
enum Zip {
    struct Entry {
        var name: String
        var data: Data
    }

    static func read(_ zip: Data) -> [Entry]? {
        let b = [UInt8](zip)
        func u16(_ i: Int) -> Int { i + 2 <= b.count ? Int(b[i]) | Int(b[i + 1]) << 8 : 0 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        // End of central directory, searched from the end (a comment may follow it).
        guard b.count >= 22, let eocd = stride(from: b.count - 22, through: max(0, b.count - 22 - 65_535), by: -1).first(where: { u32($0) == 0x0605_4B50 })
        else { return nil }
        var p = u32(eocd + 16)
        var entries: [Entry] = []
        for _ in 0..<u16(eocd + 10) {
            guard u32(p) == 0x0201_4B50 else { return nil }
            let method = u16(p + 10), packed = u32(p + 20), size = u32(p + 24)
            let nameLength = u16(p + 28), extra = u16(p + 30), comment = u16(p + 32), local = u32(p + 42)
            guard p + 46 + nameLength <= b.count, u32(local) == 0x0403_4B50 else { return nil }
            let name = String(decoding: b[(p + 46)..<(p + 46 + nameLength)], as: UTF8.self)
            let start = local + 30 + u16(local + 26) + u16(local + 28)
            guard start + packed <= b.count else { return nil }
            let raw = Data(b[start..<(start + packed)])
            switch method {
            case 0: entries.append(Entry(name: name, data: raw))
            case 8:
                guard let data = inflate(raw, size: size) else { return nil }
                entries.append(Entry(name: name, data: data))
            default: return nil
            }
            p += 46 + nameLength + extra + comment
        }
        return entries
    }

    static func write(_ entries: [Entry]) -> Data {
        var out = Data(), directory = Data()
        func put16(_ v: Int, _ d: inout Data) { d.append(UInt8(v & 0xFF)); d.append(UInt8(v >> 8 & 0xFF)) }
        func put32(_ v: Int, _ d: inout Data) { put16(v & 0xFFFF, &d); put16(v >> 16 & 0xFFFF, &d) }
        for e in entries {
            let name = Data(e.name.utf8), crc = crc32(e.data)
            let packed = deflate(e.data)
            let method = packed.map { $0.count < e.data.count } == true ? 8 : 0
            let body = method == 8 ? packed! : e.data
            let offset = out.count
            func header(_ d: inout Data, central: Bool) {
                if central { put16(20, &d) }  // made by
                put16(20, &d); put16(0x0800, &d); put16(method, &d)  // version, UTF-8 names, method
                put16(0, &d); put16(0x21, &d)  // time, date (1980-01-01)
                put32(Int(crc), &d); put32(body.count, &d); put32(e.data.count, &d)
                put16(name.count, &d); put16(0, &d)
                if central { put16(0, &d); put16(0, &d); put16(0, &d); put32(0, &d); put32(offset, &d) }
                d.append(name)
            }
            put32(0x0403_4B50, &out); header(&out, central: false); out.append(body)
            put32(0x0201_4B50, &directory); header(&directory, central: true)
        }
        let start = out.count
        out.append(directory)
        put32(0x0605_4B50, &out); put16(0, &out); put16(0, &out)
        put16(entries.count, &out); put16(entries.count, &out)
        put32(directory.count, &out); put32(start, &out); put16(0, &out)
        return out
    }

    private static func inflate(_ data: Data, size: Int) -> Data? {
        if size == 0 { return Data() }
        var out = Data(count: size)
        let n = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n == size ? out : nil
    }

    private static func deflate(_ data: Data) -> Data? {
        guard data.count > 64 else { return nil }
        var out = Data(count: data.count + 1024)
        let n = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, data.count + 1024,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n > 0 ? out.prefix(n) : nil
    }

    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in data { c = table[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}
