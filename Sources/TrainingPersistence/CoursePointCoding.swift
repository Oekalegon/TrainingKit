import Foundation
import TrainingCore

/// The binary form ``ZCourseRecord`` stores a course's points in (IOS-156), like ``RoutePointCoding`` for routes: a
/// one-byte version, a little-endian `UInt32` count, then three little-endian `Double`s a point (latitude, longitude,
/// altitude), 24 bytes, with NaN standing for a missing altitude.
enum CoursePointCoding {
    /// Thrown by ``decode(_:)`` for data it didn't write.
    enum DecodingError: Error, Equatable {
        /// The first byte isn't a version this code knows.
        case unknownVersion(UInt8)
        /// The data is shorter or longer than its count says.
        case wrongLength
    }

    private static let version: UInt8 = 1
    private static let headerSize = 5
    private static let pointSize = 3 * MemoryLayout<UInt64>.size

    static func encode(_ points: [CoursePoint]) -> Data {
        var data = Data(capacity: headerSize + points.count * pointSize)
        data.append(version)
        append(UInt32(points.count).littleEndian, to: &data)
        for point in points {
            for value in [point.latitude, point.longitude, point.altitude ?? .nan] {
                append(value.bitPattern.littleEndian, to: &data)
            }
        }
        return data
    }

    static func decode(_ data: Data) throws -> [CoursePoint] {
        let bytes = [UInt8](data)
        guard let first = bytes.first else { throw DecodingError.wrongLength }
        guard first == version else { throw DecodingError.unknownVersion(first) }
        guard bytes.count >= headerSize else { throw DecodingError.wrongLength }
        let count = Int(integer(bytes[1..<headerSize], as: UInt32.self))
        guard bytes.count == headerSize + count * pointSize else { throw DecodingError.wrongLength }

        var points: [CoursePoint] = []
        points.reserveCapacity(count)
        var offset = headerSize
        func next() -> Double {
            defer { offset += 8 }
            return Double(bitPattern: integer(bytes[offset..<offset + 8], as: UInt64.self))
        }
        for _ in 0..<count {
            let latitude = next(), longitude = next(), altitude = next()
            points.append(CoursePoint(latitude: latitude, longitude: longitude, altitude: altitude.isNaN ? nil : altitude))
        }
        return points
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
    }

    /// The integer whose little-endian bytes are `bytes`.
    private static func integer<T: FixedWidthInteger>(_ bytes: ArraySlice<UInt8>, as type: T.Type) -> T {
        var value = T.zero
        for (shift, byte) in bytes.enumerated() {
            value |= T(byte) << (shift * 8)
        }
        return value
    }
}
