import Foundation
import TrainingCore

/// The binary form ``ActivityRouteRecord`` stores a route's points in.
///
/// A route has a point a second or so, thousands per workout, which as JSON (what
/// `PersistenceCoding` writes for the other records) costs well over 100 bytes a point. Here every
/// point is five little-endian `Double`s (latitude, longitude, altitude, timestamp as seconds since
/// the reference date, horizontal accuracy), 40 bytes, with NaN standing for a missing altitude or
/// accuracy. A one-byte version and a `UInt32` count come first.
enum RoutePointCoding {
    /// Thrown by ``decode(_:)`` for data it didn't write.
    enum DecodingError: Error, Equatable {
        /// The first byte isn't a version this code knows.
        case unknownVersion(UInt8)
        /// The data is shorter or longer than its count says.
        case wrongLength
    }

    private static let version: UInt8 = 1
    private static let headerSize = 5
    private static let pointSize = 5 * MemoryLayout<UInt64>.size

    static func encode(_ points: [RoutePoint]) -> Data {
        var data = Data(capacity: headerSize + points.count * pointSize)
        data.append(version)
        append(UInt32(points.count).littleEndian, to: &data)
        for point in points {
            for value in [
                point.latitude, point.longitude, point.altitude ?? .nan,
                point.timestamp.timeIntervalSinceReferenceDate, point.horizontalAccuracy ?? .nan,
            ] {
                append(value.bitPattern.littleEndian, to: &data)
            }
        }
        return data
    }

    static func decode(_ data: Data) throws -> [RoutePoint] {
        let bytes = [UInt8](data)
        guard let first = bytes.first else { throw DecodingError.wrongLength }
        guard first == version else { throw DecodingError.unknownVersion(first) }
        guard bytes.count >= headerSize else { throw DecodingError.wrongLength }
        let count = Int(UInt32(littleEndianBytes: bytes[1..<headerSize]))
        guard bytes.count == headerSize + count * pointSize else { throw DecodingError.wrongLength }

        var points: [RoutePoint] = []
        points.reserveCapacity(count)
        var offset = headerSize
        func next() -> Double {
            defer { offset += 8 }
            return Double(bitPattern: UInt64(littleEndianBytes: bytes[offset..<offset + 8]))
        }
        for _ in 0..<count {
            let latitude = next(), longitude = next(), altitude = next(), time = next(), accuracy = next()
            points.append(RoutePoint(
                latitude: latitude, longitude: longitude, altitude: altitude.isNaN ? nil : altitude,
                timestamp: Date(timeIntervalSinceReferenceDate: time),
                horizontalAccuracy: accuracy.isNaN ? nil : accuracy
            ))
        }
        return points
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
    }
}

private extension FixedWidthInteger {
    /// The integer whose little-endian bytes are `bytes` (exactly `MemoryLayout<Self>.size` of them).
    init(littleEndianBytes bytes: ArraySlice<UInt8>) {
        var value = Self.zero
        for (shift, byte) in bytes.enumerated() {
            value |= Self(byte) << (shift * 8)
        }
        self = value
    }
}
