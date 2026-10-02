import Foundation

/// Splits encoded Frames into BLE-sized chunks and reassembles them.
/// Wire format: 4-byte big-endian length, then the frame bytes, cut into `mtu`-sized writes.
public enum BLEFraming {
    /// Upper bound for one frame; protects the receiver from a huge declared length.
    public static let maxFrameSize = 64 * 1024

    public static func chunks(_ frame: Data, mtu: Int) -> [Data] {
        precondition(mtu > 0)
        var length = UInt32(frame.count).bigEndian
        let stream = Data(bytes: &length, count: 4) + frame
        return stride(from: 0, to: stream.count, by: mtu).map {
            stream.subdata(in: $0..<min($0 + mtu, stream.count))
        }
    }

    public struct Reassembler: Sendable {
        public enum Failure: Error, Equatable { case frameTooLarge }

        private var buffer = Data()

        public init() {}

        /// Feed one received chunk; returns every frame it completed.
        public mutating func append(_ chunk: Data) throws -> [Data] {
            buffer.append(chunk)
            var frames: [Data] = []
            while buffer.count >= 4 {
                let length = Int(buffer.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
                guard length <= BLEFraming.maxFrameSize else {
                    buffer.removeAll()
                    throw Failure.frameTooLarge
                }
                guard buffer.count >= 4 + length else { break }
                frames.append(Data(buffer.dropFirst(4).prefix(length)))
                buffer = Data(buffer.dropFirst(4 + length))
            }
            return frames
        }
    }
}
