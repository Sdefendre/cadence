import Foundation

/// A deliberately small reader for the converted HTDemucs checkpoint. The format stores a
/// JSON header followed by contiguous little-endian tensor data. Cadence accepts only the
/// Float16 and Float32 tensors used by the pinned model, and validates every byte range before
/// converting it to the same tensor representation as a PyTorch checkpoint.
struct SafeTensors {
  let state: [String: TorchCheckpoint.Tensor]
  let sources: [String]
  let segment: Double

  init(contentsOf url: URL) throws {
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    guard data.count >= 8 else { throw TorchCheckpoint.CheckpointError.unreadable("SafeTensors header is truncated") }
    let headerLength = data.withUnsafeBytes { raw in
      Int(clamping: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt64.self)))
    }
    guard headerLength >= 2, headerLength <= data.count - 8,
          let root = try JSONSerialization.jsonObject(with: data.subdata(in: 8..<(8 + headerLength))) as? [String: Any]
    else { throw TorchCheckpoint.CheckpointError.unreadable("invalid SafeTensors header") }
    let payload = 8 + headerLength
    let tensors = root.compactMap { key, value -> (String, [String: Any])? in
      key == "__metadata__" ? nil : (value as? [String: Any]).map { (key, $0) }
    }
    guard let first = tensors.first?.0, let separator = first.firstIndex(of: ".") else {
      throw TorchCheckpoint.CheckpointError.unreadable("no HTDemucs tensors")
    }
    let prefix = String(first[..<separator]) + "."
    guard tensors.allSatisfy({ $0.0.hasPrefix(prefix) }) else {
      throw TorchCheckpoint.CheckpointError.unreadable("multiple SafeTensors model prefixes")
    }
    var built: [String: TorchCheckpoint.Tensor] = [:]
    for (fullName, entry) in tensors {
      guard let dtype = entry["dtype"] as? String,
            let rawShape = entry["shape"] as? [NSNumber],
            let range = entry["data_offsets"] as? [NSNumber], range.count == 2
      else { throw TorchCheckpoint.CheckpointError.unreadable("invalid tensor header for \(fullName)") }
      let shape = rawShape.map(\.intValue)
      guard !shape.contains(where: { $0 <= 0 }) else { throw TorchCheckpoint.CheckpointError.unreadable("invalid shape for \(fullName)") }
      var count = 1
      for dimension in shape {
        guard dimension <= (data.count - payload) / count else {
          throw TorchCheckpoint.CheckpointError.unreadable("tensor dimensions exceed the payload")
        }
        count *= dimension
      }
      let width: Int
      switch dtype { case "F16": width = 2; case "F32": width = 4
      default: throw TorchCheckpoint.CheckpointError.unreadable("unsupported \(dtype) tensor \(fullName)") }
      let lower = range[0].intValue, upper = range[1].intValue
      guard lower >= 0, upper >= lower, upper <= data.count - payload, count <= (upper - lower) / width, upper - lower == count * width else {
        throw TorchCheckpoint.CheckpointError.unreadable("invalid byte range for \(fullName)")
      }
      var values = [Float](repeating: 0, count: count)
      data.withUnsafeBytes { bytes in
        for index in values.indices {
          let offset = payload + lower + index * width
          switch width {
          case 2:
            let bits = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
            values[index] = Float(Float16(bitPattern: bits))
          default:
            let bits = UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
            values[index] = Float(bitPattern: bits)
          }
        }
      }
      guard values.allSatisfy(\.isFinite) else { throw TorchCheckpoint.CheckpointError.unreadable("non-finite tensor \(fullName)") }
      built[String(fullName.dropFirst(prefix.count))] = .init(shape: shape, values: values)
    }
    guard let metadata = root["__metadata__"] as? [String: String],
          let configuration = metadata.values.compactMap({ value -> [String: Any]? in
            guard let data = value.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return json
          }).first(where: { ($0["class_name"] as? String) == "HTDemucs" }),
          let kwargs = configuration["kwargs"] as? [String: Any],
          let sourceNames = kwargs["sources"] as? [String], !sourceNames.isEmpty
    else { throw TorchCheckpoint.CheckpointError.unreadable("missing HTDemucs metadata") }
    state = built
    sources = sourceNames
    if let fraction = kwargs["segment"] as? [String: Any],
       let numerator = fraction["numerator"] as? NSNumber, let denominator = fraction["denominator"] as? NSNumber,
       denominator.doubleValue != 0 {
      segment = numerator.doubleValue / denominator.doubleValue
    } else {
      segment = (kwargs["segment"] as? NSNumber)?.doubleValue ?? 7.8
    }
  }
}
