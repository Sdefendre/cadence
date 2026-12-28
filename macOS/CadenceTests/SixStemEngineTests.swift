//
//  SixStemEngineTests.swift
//  CadenceTests
//

import Foundation
@testable import CadenceEngine
import Testing

/// Regression coverage for the real six-source HTDemucs checkpoint. This deliberately checks
/// checkpoint metadata and architecture rather than pretending a four-source checkpoint has
/// extra outputs.
struct SixStemEngineTests {
  private var modelURL: URL? {
    Bundle.main.url(forResource: "htdemucs_6s", withExtension: "safetensors")
  }

  @Test func theSixStemCheckpointHasTheExpectedSourcesAndArchitecture() throws {
    let url = try #require(modelURL, "Run Scripts/fetch-stem-model.sh to install htdemucs_6s")
    let checkpoint = try SafeTensors(contentsOf: url)
    #expect(checkpoint.sources == StemSplitter.sixStemNames.map { $0.lowercased() })
    #expect(abs(checkpoint.segment - 7.8) < 1e-9)
    #expect(checkpoint.state["channel_upsampler.weight"] == nil)
    #expect(checkpoint.state["crosstransformer.norm_in.weight"]?.shape == [384])
    #expect(checkpoint.state["decoder.3.conv_tr.weight"]?.shape == [48, 24, 8, 1])
    #expect(checkpoint.state["tdecoder.3.conv_tr.weight"]?.shape == [48, 12, 8])
  }

  @Test func theSixStemEngineProducesSixFiniteStereoOutputs() throws {
    let url = try #require(modelURL)
    let model = try HTDemucs(checkpoint: url)
    let count = 1_024
    let input = (0..<count).map { index in
      Float(sin(Double(index) * 0.071) + 0.2 * sin(Double(index) * 0.19))
    }
    let stems = model.separate(left: input, right: input)
    #expect(model.sourceNames == StemSplitter.sixStemNames.map { $0.lowercased() })
    #expect(stems.count == StemSplitter.sixStemNames.count)
    #expect(stems.allSatisfy { $0.count == 2 && $0.allSatisfy { $0.count == count && $0.allSatisfy(\.isFinite) } })
  }
}
