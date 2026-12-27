//
//  CadenceEffectsDSPKernel.hpp
//  CadenceEffects
//

#pragma once

#include <cmath>

#import <AudioToolbox/AudioToolbox.h>
#import <algorithm>
#import <span>
#import <array>

#import "CadenceEffectsParameterAddresses.h"
#import "ChannelEQ.hpp"
#import "Compressor.hpp"
#import "Reverb.hpp"
#import "Delay.hpp"
#import "RetroSynth.hpp"
#import "DrumMachine.hpp"
#import "Sampler.hpp"
#import "Dynamics.hpp"
#import "Colour.hpp"
#import "ConvolutionReverb.hpp"
#import "VocalStrip.hpp"
#import "SessionDrummer.hpp"
#import "Mastering.hpp"
#import "Modulation.hpp"
#import "Utility.hpp"
#import "MultibandCompressor.hpp"
#import "Keys.hpp"

/// How many samples have been written to an analyser tap (see `setAnalyserTap`), read
/// safely from another thread.
inline uint32_t CadenceAnalyserWritten(uint32_t const *written) {
  return __atomic_load_n(written, __ATOMIC_ACQUIRE);
}

/// A meter's latest value (see `setMeters`), read safely from another thread.
inline float CadenceMeterValue(float const *meters, CadenceMeter meter) {
  float value;
  __atomic_load(meters + meter, &value, __ATOMIC_RELAXED);
  return value;
}

/// The Compressor's output level for an input level (both dB), for drawing its curve.
inline float CadenceCompressorCurve(float input, float threshold, float ratio, float knee) {
  return cadence::Compressor::curve(input, threshold, ratio, knee);
}

/// The Saturation's curve (level-matched) at an input, for drawing it.
inline float CadenceSaturationCurve(float input, float drive, int type) {
  return cadence::Saturation::curve(input, drive, type);
}

/// The Reverb's wet tone (its low and high cuts) in dB at a frequency.
inline float CadenceReverbTone(float lowCut, float highCut, double sampleRate, float frequency) {
  return cadence::Reverb::toneDecibels(lowCut, highCut, sampleRate, frequency);
}

/// The Channel EQ's gain in decibels at each frequency, from its parameters (indexed by
/// address), for drawing its curve.
inline void CadenceChannelEQResponse(
  float const *parameters, double sampleRate, float const *frequencies, float *decibels, int count) {
  cadence::ChannelEQ::response(parameters, sampleRate, frequencies, decibels, count);
}

/// Mastering's EQ curve for the window: `gains` are the five bands' settings.
inline void CadenceMasteringEQResponse(
  int character, float eqAmount, float const *gains, double sampleRate, float const *frequencies, float *decibels, int count) {
  cadence::Mastering::response(character, eqAmount, gains, sampleRate, frequencies, decibels, count);
}

/*
 CadenceEffectsDSPKernel
 Runs whichever effect the Audio Unit was created as. As a non-ObjC class, this is safe to
 use from the render thread: it never allocates or locks there.
 */
class CadenceEffectsDSPKernel {
public:
  void setKind(CadenceEffectKind kind) { mKind = kind; }

  void initialize(int inputChannelCount, int outputChannelCount, double inSampleRate) {
    mSampleRate = inSampleRate;
    mInputChannelCount = inputChannelCount;
    mOutputChannelCount = outputChannelCount;
    switch (mKind) {
      case CadenceEffectKindChannelEQ: mChannelEQ.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindCompressor: mCompressor.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindReverb: mReverb.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindDelay: mDelay.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindRetroSynth: mSynth.initialize(inSampleRate); break;
      case CadenceEffectKindDrumMachine: mDrums.initialize(inSampleRate); break;
      case CadenceEffectKindSampler: mSampler.initialize(inSampleRate); break;
      case CadenceEffectKindNoiseGate: mGate.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindTransientShaper: mShaper.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindMaximizer: mMaximizer.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindDeEsser: mDeEsser.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindSaturation: mSaturation.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindDoubler: mDoubler.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindConvolutionReverb: mConvolution.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindVocalStrip: mVocalStrip.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindSessionDrummer: mDrummer.initialize(inSampleRate); break;
      case CadenceEffectKindMastering: mMastering.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindChorus: mChorus.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindFlanger: mFlanger.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindPhaser: mPhaser.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindTremolo: mTremolo.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindGain: mGain.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindTuner: mTuner.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindMultibandCompressor: mMultiband.initialize(outputChannelCount, inSampleRate); break;
      case CadenceEffectKindElectricPiano: mElectricPiano.initialize(inSampleRate); break;
      case CadenceEffectKindOrgan: mOrgan.initialize(inSampleRate); break;
    }
  }

  void deInitialize() {}

  // MARK: - Bypass
  bool isBypassed() { return mBypassed; }

  void setBypass(bool shouldBypass) { mBypassed = shouldBypass; }

  // MARK: - Parameter Getter / Setter
  void setParameter(AUParameterAddress address, AUValue value) {
    switch (mKind) {
      case CadenceEffectKindChannelEQ: mChannelEQ.setParameter(address, value); break;
      case CadenceEffectKindCompressor: mCompressor.setParameter(address, value); break;
      case CadenceEffectKindReverb: mReverb.setParameter(address, value); break;
      case CadenceEffectKindDelay: mDelay.setParameter(address, value); break;
      case CadenceEffectKindRetroSynth: mSynth.setParameter(address, value); break;
      case CadenceEffectKindDrumMachine: mDrums.setParameter(address, value); break;
      case CadenceEffectKindSampler: mSampler.setParameter(address, value); break;
      case CadenceEffectKindNoiseGate: mGate.setParameter(address, value); break;
      case CadenceEffectKindTransientShaper: mShaper.setParameter(address, value); break;
      case CadenceEffectKindMaximizer: mMaximizer.setParameter(address, value); break;
      case CadenceEffectKindDeEsser: mDeEsser.setParameter(address, value); break;
      case CadenceEffectKindSaturation: mSaturation.setParameter(address, value); break;
      case CadenceEffectKindDoubler: mDoubler.setParameter(address, value); break;
      case CadenceEffectKindConvolutionReverb: mConvolution.setParameter(address, value); break;
      case CadenceEffectKindVocalStrip: mVocalStrip.setParameter(address, value); break;
      case CadenceEffectKindSessionDrummer: mDrummer.setParameter(address, value); break;
      case CadenceEffectKindMastering: mMastering.setParameter(address, value); break;
      case CadenceEffectKindChorus: mChorus.setParameter(address, value); break;
      case CadenceEffectKindFlanger: mFlanger.setParameter(address, value); break;
      case CadenceEffectKindPhaser: mPhaser.setParameter(address, value); break;
      case CadenceEffectKindTremolo: mTremolo.setParameter(address, value); break;
      case CadenceEffectKindGain: mGain.setParameter(address, value); break;
      case CadenceEffectKindTuner: mTuner.setParameter(address, value); break;
      case CadenceEffectKindMultibandCompressor: mMultiband.setParameter(address, value); break;
      case CadenceEffectKindElectricPiano: mElectricPiano.setParameter(address, value); break;
      case CadenceEffectKindOrgan: mOrgan.setParameter(address, value); break;
    }
  }

  AUValue getParameter(AUParameterAddress address) {
    // Returns the setting, not where a glide toward it has got to.
    switch (mKind) {
      case CadenceEffectKindChannelEQ: return mChannelEQ.parameter(address);
      case CadenceEffectKindCompressor: return mCompressor.parameter(address);
      case CadenceEffectKindReverb: return mReverb.parameter(address);
      case CadenceEffectKindDelay: return mDelay.parameter(address);
      case CadenceEffectKindRetroSynth: return mSynth.parameter(address);
      case CadenceEffectKindDrumMachine: return mDrums.parameter(address);
      case CadenceEffectKindSampler: return mSampler.parameter(address);
      case CadenceEffectKindNoiseGate: return mGate.parameter(address);
      case CadenceEffectKindTransientShaper: return mShaper.parameter(address);
      case CadenceEffectKindMaximizer: return mMaximizer.parameter(address);
      case CadenceEffectKindDeEsser: return mDeEsser.parameter(address);
      case CadenceEffectKindSaturation: return mSaturation.parameter(address);
      case CadenceEffectKindDoubler: return mDoubler.parameter(address);
      case CadenceEffectKindConvolutionReverb: return mConvolution.parameter(address);
      case CadenceEffectKindVocalStrip: return mVocalStrip.parameter(address);
      case CadenceEffectKindSessionDrummer: return mDrummer.parameter(address);
      case CadenceEffectKindMastering: return mMastering.parameter(address);
      case CadenceEffectKindChorus: return mChorus.parameter(address);
      case CadenceEffectKindFlanger: return mFlanger.parameter(address);
      case CadenceEffectKindPhaser: return mPhaser.parameter(address);
      case CadenceEffectKindTremolo: return mTremolo.parameter(address);
      case CadenceEffectKindGain: return mGain.parameter(address);
      case CadenceEffectKindTuner: return mTuner.parameter(address);
      case CadenceEffectKindMultibandCompressor: return mMultiband.parameter(address);
      case CadenceEffectKindElectricPiano: return mElectricPiano.parameter(address);
      case CadenceEffectKindOrgan: return mOrgan.parameter(address);
    }
    return 0;
  }

  /// How long the effect keeps sounding after its input stops, in seconds.
  double tailSeconds() const {
    switch (mKind) {
      case CadenceEffectKindReverb: return mReverb.tailSeconds();
      case CadenceEffectKindDelay: return mDelay.tailSeconds(mLastTempo);
      case CadenceEffectKindConvolutionReverb: return mConvolution.tailSeconds();
      case CadenceEffectKindDoubler: return 0.1;
      case CadenceEffectKindChorus: return 0.05;
      case CadenceEffectKindFlanger: return 0.5;
      case CadenceEffectKindPhaser: return 0.1;
      default: return 0;
    }
  }

  /// How late the effect's output is, in samples at `sampleRate`: the Maximizer's look-ahead,
  /// the convolution's block, and Mastering's oversampling and look-ahead.
  int latencySamples(double sampleRate) const {
    switch (mKind) {
      case CadenceEffectKindMaximizer: return cadence::Maximizer::lookAhead(sampleRate);
      case CadenceEffectKindMastering: return cadence::Mastering::latency(sampleRate);
      case CadenceEffectKindConvolutionReverb: return cadence::ConvolutionReverb::blockSize;
      default: return 0;
    }
  }

  // MARK: - Max Frames
  AUAudioFrameCount maximumFramesToRender() const { return mMaxFramesToRender; }

  void setMaximumFramesToRender(const AUAudioFrameCount &maxFrames) { mMaxFramesToRender = maxFrames; }

  // MARK: - Musical Context
  void setMusicalContextBlock(AUHostMusicalContextBlock contextBlock) { mMusicalContextBlock = contextBlock; }
  void setTransportStateBlock(AUHostTransportStateBlock transportBlock) { mTransportStateBlock = transportBlock; }

  // MARK: - Session Drummer

  /// The drummer's part (see `cadence::SessionDrummer::setPart`).
  void setDrummerPart(DrummerPart const *part) { mDrummer.setPart(part); }
  void setMIDIOutput(AUMIDIOutputEventBlock block) { mDrummer.setMIDIOutput(block); }
  void setAppleKit(AudioUnit unit) { mDrummer.setAppleKit(unit); }

  // MARK: - Analyser

  /// Where to copy the output (mixed to mono) for an analyser to read: a ring of
  /// `capacity` samples, and a running count of samples written.
  void setAnalyserTap(float *samples, uint32_t capacity, uint32_t *written) {
    mTapSamples = samples;
    mTapCapacity = capacity;
    mTapWritten = written;
  }

  /// Where to publish meter levels (`CadenceMeterCount` floats; see `CadenceMeter`).
  void setMeters(float *meters) { mMeters = meters; }

  // MARK: - Sampler

  /// The Sampler's zones (see `cadence::Sampler::setKeymap`).
  void setKeymap(SamplerKeymap const *keymap) { mSampler.setKeymap(keymap); }
  /// The sample the Sampler's window shows (see `cadence::Sampler::setShownSample`).
  void setShownSample(float const *left) { mSampler.setShownSample(left); }

  // MARK: - Convolution and loudness

  /// The Convolution Reverb's impulse response (see `cadence::ConvolutionReverb::setImpulse`).
  void setImpulse(cadence::ConvolutionImpulse const *impulse) { mConvolution.setImpulse(impulse); }

  /// Starts the Maximizer's integrated loudness and true peak again.
  void resetLoudness() { mMaximizer.resetLoudness(); }

  /// Mastering's Listen: start (afresh) or stop, and what it has heard so far.
  void masteringListen(bool on) { mMastering.listen(on); }
  bool masteringIsListening() const { return mMastering.isListening(); }
  int masteringListenedBlocks() const { return mMastering.listenedBlocks(); }
  cadence::MasteringListenBlock masteringListenedBlock(int index) const { return mMastering.listenedBlock(index); }

  // MARK: - Notes from the interface

  /// Queues a MIDI message from the instrument's own interface (its on-screen keyboard),
  /// played at the start of the next render. Called from one thread (the main thread).
  void queueInterfaceMIDI(uint8_t status, uint8_t data1, uint8_t data2) {
    uint32_t write = __atomic_load_n(&mInterfaceWrite, __ATOMIC_RELAXED);
    uint32_t read = __atomic_load_n(&mInterfaceRead, __ATOMIC_ACQUIRE);
    if (write - read >= interfaceQueueSize) return;  // full: drop it
    mInterfaceQueue[write % interfaceQueueSize] = uint32_t(status) << 16 | uint32_t(data1) << 8 | data2;
    __atomic_store_n(&mInterfaceWrite, write + 1, __ATOMIC_RELEASE);
  }

  // MARK: - Internal Process
  void process(std::span<float const *> inputBuffers, std::span<float *> outputBuffers, AUEventSampleTime bufferStartTime, AUAudioFrameCount frameCount) {
    // Notes played on the interface's keyboard.
    uint32_t write = __atomic_load_n(&mInterfaceWrite, __ATOMIC_ACQUIRE);
    uint32_t read = __atomic_load_n(&mInterfaceRead, __ATOMIC_RELAXED);
    for (; read != write; ++read) {
      uint32_t message = mInterfaceQueue[read % interfaceQueueSize];
      midi(uint8_t(message >> 16), uint8_t(message >> 8), uint8_t(message));
    }
    __atomic_store_n(&mInterfaceRead, read, __ATOMIC_RELEASE);

    if (mBypassed) {
      for (UInt32 channel = 0; channel < std::min(inputBuffers.size(), outputBuffers.size()); ++channel) {
        if (inputBuffers[channel] != outputBuffers[channel]) {
          std::copy_n(inputBuffers[channel], frameCount, outputBuffers[channel]);
        }
      }
    } else {
      switch (mKind) {
        case CadenceEffectKindChannelEQ: mChannelEQ.process(inputBuffers, outputBuffers, int(frameCount)); break;
        case CadenceEffectKindCompressor:
          mCompressor.process(inputBuffers, outputBuffers, int(frameCount));
          meter(CadenceMeterInputPeak, mCompressor.lastInputPeak);
          meter(CadenceMeterOutputPeak, mCompressor.lastOutputPeak);
          meter(CadenceMeterGainReduction, mCompressor.lastReduction);
          break;
        case CadenceEffectKindReverb: mReverb.process(inputBuffers, outputBuffers, int(frameCount)); break;
        case CadenceEffectKindDelay: {
          double tempo = hostTempo();
          mDelay.process(inputBuffers, outputBuffers, int(frameCount), tempo);
          meter(CadenceMeterTempo, float(tempo));
          break;
        }
        case CadenceEffectKindRetroSynth: mSynth.process(outputBuffers, int(frameCount)); break;
        case CadenceEffectKindDrumMachine:
          mDrums.process(outputBuffers, int(frameCount));
          for (int pad = 0; pad < cadence::DrumMachine::padCount; ++pad) {
            meter(CadenceMeter(CadenceMeterFirstPad + pad), mDrums.activity(pad));
          }
          break;
        case CadenceEffectKindNoiseGate:
          mGate.process(inputBuffers, outputBuffers, int(frameCount));
          levels(mGate.meters, mGate.lastReduction);
          meter(CadenceMeterGateOpen, mGate.isOpen() ? 1 : 0);
          break;
        case CadenceEffectKindTransientShaper:
          mShaper.process(inputBuffers, outputBuffers, int(frameCount));
          levels(mShaper.meters, mShaper.lastGain);
          break;
        case CadenceEffectKindMaximizer:
          mMaximizer.process(inputBuffers, outputBuffers, int(frameCount));
          levels(mMaximizer.meters, mMaximizer.lastReduction);
          meter(CadenceMeterMomentary, mMaximizer.loudness.momentary);
          meter(CadenceMeterShortTerm, mMaximizer.loudness.shortTerm);
          meter(CadenceMeterIntegrated, mMaximizer.loudness.integrated);
          meter(CadenceMeterTruePeak, mMaximizer.loudness.truePeak());
          break;
        case CadenceEffectKindDeEsser:
          mDeEsser.process(inputBuffers, outputBuffers, int(frameCount));
          levels(mDeEsser.meters, mDeEsser.lastReduction);
          break;
        case CadenceEffectKindSaturation:
          mSaturation.process(inputBuffers, outputBuffers, int(frameCount));
          levels(mSaturation.meters, 0);
          break;
        case CadenceEffectKindDoubler:
          mDoubler.process(inputBuffers, outputBuffers, int(frameCount));
          levels(mDoubler.meters, 0);
          break;
        case CadenceEffectKindConvolutionReverb:
          mConvolution.process(inputBuffers, outputBuffers, int(frameCount));
          levels(mConvolution.meters, 0);
          break;
        case CadenceEffectKindVocalStrip:
          mVocalStrip.process(inputBuffers, outputBuffers, int(frameCount));
          levels(mVocalStrip.meters, mVocalStrip.lastCompression);
          meter(CadenceMeter(CadenceMeterFirstPad), mVocalStrip.lastDeEssing);
          break;
        case CadenceEffectKindMastering:
          mMastering.process(inputBuffers, outputBuffers, int(frameCount));
          levels(mMastering.meters, mMastering.lastCompression);
          meter(CadenceMeterInputLoudness, mMastering.inputLoudness);
          meter(CadenceMeterOutputLoudness, mMastering.outputLoudness);
          meter(CadenceMeterLimiting, mMastering.lastLimiting);
          meter(CadenceMeterTruePeak, mMastering.outputTruePeak);
          meter(CadenceMeterMakeUp, mMastering.makeUp);
          break;
        case CadenceEffectKindSampler:
          mSampler.process(outputBuffers, int(frameCount));
          for (int index = 0; index < cadence::Sampler::shownPlayheads; ++index) {
            meter(CadenceMeter(CadenceMeterFirstPlayhead + index), mSampler.playhead(index));
          }
          break;
        case CadenceEffectKindChorus:
          mChorus.process(inputBuffers, outputBuffers, int(frameCount));
          levels(mChorus.meters, 0);
          meter(CadenceMeterLFO, float(mChorus.phase()));
          break;
        case CadenceEffectKindFlanger:
          mFlanger.process(inputBuffers, outputBuffers, int(frameCount));
          levels(mFlanger.meters, 0);
          meter(CadenceMeterLFO, float(mFlanger.phase()));
          break;
        case CadenceEffectKindPhaser:
          mPhaser.process(inputBuffers, outputBuffers, int(frameCount));
          levels(mPhaser.meters, 0);
          meter(CadenceMeterLFO, float(mPhaser.phase()));
          break;
        case CadenceEffectKindTremolo: {
          double tempo = hostTempo();
          mTremolo.process(inputBuffers, outputBuffers, int(frameCount), tempo);
          levels(mTremolo.meters, 0);
          meter(CadenceMeterLFO, float(mTremolo.phase()));
          meter(CadenceMeterTremoloLeft, mTremolo.gain(0));
          meter(CadenceMeterTremoloRight, mTremolo.gain(1));
          meter(CadenceMeterTempo, float(tempo));
          break;
        }
        case CadenceEffectKindGain:
          mGain.process(inputBuffers, outputBuffers, int(frameCount));
          levels(mGain.meters, 0);
          break;
        case CadenceEffectKindTuner:
          mTuner.process(inputBuffers, outputBuffers, int(frameCount));
          meter(CadenceMeterTunerFrequency, mTuner.frequency());
          meter(CadenceMeterTunerClarity, mTuner.clarity());
          break;
        case CadenceEffectKindMultibandCompressor: {
          mMultiband.process(inputBuffers, outputBuffers, int(frameCount));
          float deepest = 0;
          for (int band = 0; band < cadence::MultibandCompressor::bandCount; ++band) {
            meter(CadenceMeter(CadenceMeterFirstBandReduction + band), mMultiband.reduction(band));
            deepest = std::min(deepest, mMultiband.reduction(band));
          }
          levels(mMultiband.meters, deepest);
          break;
        }
        case CadenceEffectKindElectricPiano: mElectricPiano.process(outputBuffers, int(frameCount)); break;
        case CadenceEffectKindOrgan:
          mOrgan.process(outputBuffers, int(frameCount));
          meter(CadenceMeterLFO, mOrgan.hornRate());
          break;
        case CadenceEffectKindSessionDrummer: {
          DrummerClock clock = drummerClock(bufferStartTime, frameCount);
          mDrummer.process(outputBuffers, int(frameCount), bufferStartTime, clock);
          meter(CadenceMeterPartPosition, float(mDrummer.partPosition()));
          meter(CadenceMeterTempo, float(clock.tempo));
          meter(CadenceMeterSignature, float(clock.beatsPerBar * 100 + clock.beatUnit));
          for (int pad = 0; pad < cadence::DrumMachine::padCount; ++pad) {
            meter(CadenceMeter(CadenceMeterFirstPad + pad), mDrummer.activity(pad));
          }
          break;
        }
      }
    }
    // An effect whose own processing went wrong (a sample that isn't a number) would stay
    // that way, silent, until it was reloaded: the block is cleaned, and the effect starts
    // afresh. Starting afresh allocates, but only ever after something has gone wrong.
    if (!isFinite(outputBuffers, frameCount)) {
      for (float *channel : outputBuffers) {
        for (AUAudioFrameCount i = 0; i < frameCount; ++i) {
          if (!std::isfinite(channel[i])) channel[i] = 0;
        }
      }
      initialize(mInputChannelCount, mOutputChannelCount, mSampleRate);
    }
    tap(outputBuffers, frameCount);
  }

  /// Whether every output sample is a number (not NaN or infinity).
  static bool isFinite(std::span<float *> outputBuffers, AUAudioFrameCount frameCount) {
    for (float *channel : outputBuffers) {
      float sum = 0;
      for (AUAudioFrameCount i = 0; i < frameCount; ++i) sum += channel[i] * 0.0f;
      // Anything times zero is zero, except NaN and infinity, which give NaN.
      if (sum != 0) return false;
    }
    return true;
  }

  void handleOneEvent(AUEventSampleTime now, AURenderEvent const *event) {
    switch (event->head.eventType) {
      case AURenderEventParameter:
      case AURenderEventParameterRamp:
        setParameter(event->parameter.parameterAddress, event->parameter.value);
        break;
      case AURenderEventMIDI:
        if (event->MIDI.length > 0) midi(event->MIDI.data[0], event->MIDI.data[1], event->MIDI.data[2]);
        break;
      case AURenderEventMIDIEventList:
        handleEventList(event->MIDIEventsList.eventList);
        break;
      default:
        break;
    }
  }

  // MARK: Member Variables
  AUHostMusicalContextBlock mMusicalContextBlock;

  double mSampleRate = 44100.0;
  int mInputChannelCount = 2;
  int mOutputChannelCount = 2;
  bool mBypassed = false;
  AUAudioFrameCount mMaxFramesToRender = 1024;

private:
  /// A MIDI 1.0 message, for the instruments.
  void midi(uint8_t status, uint8_t data1, uint8_t data2) {
    if (mKind == CadenceEffectKindRetroSynth) mSynth.midi(status, data1 & 0x7F, data2 & 0x7F);
    if (mKind == CadenceEffectKindDrumMachine) mDrums.midi(status, data1 & 0x7F, data2 & 0x7F);
    if (mKind == CadenceEffectKindSampler) mSampler.midi(status, data1 & 0x7F, data2 & 0x7F);
    if (mKind == CadenceEffectKindSessionDrummer) mDrummer.midi(status, data1 & 0x7F, data2 & 0x7F);
    if (mKind == CadenceEffectKindElectricPiano) mElectricPiano.midi(status, data1 & 0x7F, data2 & 0x7F);
    if (mKind == CadenceEffectKindOrgan) mOrgan.midi(status, data1 & 0x7F, data2 & 0x7F);
  }

  /// Where the host's song is at `sampleTime` (within this render, for `frameCount` frames):
  /// its tempo, beat, meter and whether it's playing.
  ///
  /// The drummer keeps its own steady count from block to block, and only takes the host's
  /// beat when it's somewhere else (a locate, a loop): hosts that update their position
  /// coarsely would otherwise make it double or skip hits. A host without a transport block
  /// is taken to be playing while its beat keeps moving.
  DrummerClock drummerClock(AUEventSampleTime sampleTime, AUAudioFrameCount frameCount) {
    DrummerClock clock;
    double tempo = 0, beat = 0, downbeat = 0;
    double numerator = 4;
    NSInteger denominator = 4, sampleOffset = 0;
    bool known = mMusicalContextBlock != nullptr
      && mMusicalContextBlock(&tempo, &numerator, &denominator, &beat, &sampleOffset, &downbeat);
    if (!known || tempo <= 0) {
      clock.tempo = mLastTempo;
      clock.playing = false;
      return clock;
    }
    mLastTempo = tempo;
    // The context is for the start of this render; segments later in it are further on.
    if (beat != mCycleBeat) {
      mCycleBeat = beat;
      mCycleStart = sampleTime;
    }
    clock.tempo = tempo;
    double beatsPerSample = tempo / 60.0 / mSampleRate;
    double hostBeat = beat + double(sampleTime - mCycleStart) * beatsPerSample;
    clock.beatsPerBar = int32_t(std::lround(numerator));
    clock.beatUnit = int32_t(denominator);
    if (mTransportStateBlock != nullptr) {
      AUHostTransportStateFlags flags = 0;
      if (mTransportStateBlock(&flags, nullptr, nullptr, nullptr)) {
        clock.playing = (flags & AUHostTransportStateMoving) != 0;
      }
    } else {
      // Moving if the beat has changed in the last quarter of a second.
      if (beat != mPreviousCycleBeat) mLastBeatChange = sampleTime;
      clock.playing = sampleTime - mLastBeatChange < AUEventSampleTime(mSampleRate / 4);
    }
    mPreviousCycleBeat = beat;
    // Carry on counting unless the host has gone somewhere else.
    bool following = mHasNextBeat && std::abs(hostBeat - mNextBeat) < 0.15;
    clock.beat = following ? mNextBeat : hostBeat;
    mHasNextBeat = clock.playing;
    mNextBeat = clock.beat + double(frameCount) * beatsPerSample;
    return clock;
  }

  /// Universal MIDI Packets: MIDI 1.0 channel voice messages, and MIDI 2.0 ones scaled back
  /// to MIDI 1.0's ranges.
  void handleEventList(MIDIEventList const &list) {
    MIDIEventPacket const *packet = &list.packet[0];
    for (UInt32 index = 0; index < list.numPackets; ++index) {
      if (packet->wordCount > 0) {
        UInt32 word = packet->words[0];
        UInt32 type = word >> 28;
        uint8_t status = (word >> 16) & 0xFF;
        if (type == 0x2) {
          midi(status, (word >> 8) & 0x7F, word & 0x7F);
        } else if (type == 0x4 && packet->wordCount > 1) {
          UInt32 data = packet->words[1];
          switch (status & 0xF0) {
            case 0x80:
            case 0x90: midi(status, (word >> 8) & 0x7F, std::max<UInt32>((status & 0xF0) == 0x90 ? 1 : 0, (data >> 16) >> 9)); break;
            case 0xB0: midi(status, (word >> 8) & 0x7F, data >> 25); break;
            case 0xE0: { UInt32 bend = data >> 18; midi(status, bend & 0x7F, (bend >> 7) & 0x7F); break; }
            default: break;
          }
        }
      }
      packet = MIDIEventPacketNext(packet);
    }
  }

  /// The song's tempo from the host, or 120 BPM if it doesn't say.
  double hostTempo() {
    double tempo = 0;
    if (mMusicalContextBlock != nullptr && mMusicalContextBlock(&tempo, nullptr, nullptr, nullptr, nullptr, nullptr) && tempo > 0) {
      mLastTempo = tempo;
    }
    return mLastTempo;
  }

  void levels(cadence::PeakMeters const &peaks, float reduction) {
    meter(CadenceMeterInputPeak, peaks.input);
    meter(CadenceMeterOutputPeak, peaks.output);
    meter(CadenceMeterGainReduction, reduction);
  }

  void meter(CadenceMeter which, float value) {
    if (mMeters != nullptr) __atomic_store(mMeters + which, &value, __ATOMIC_RELAXED);
  }

  void tap(std::span<float *> outputBuffers, AUAudioFrameCount frameCount) {
    if (mTapSamples == nullptr || outputBuffers.empty()) return;
    uint32_t written = *mTapWritten;
    float scale = 1.0f / float(outputBuffers.size());
    for (AUAudioFrameCount i = 0; i < frameCount; ++i) {
      float sum = 0;
      for (float *channel : outputBuffers) sum += channel[i];
      mTapSamples[(written + i) % mTapCapacity] = sum * scale;
    }
    __atomic_store_n(mTapWritten, written + frameCount, __ATOMIC_RELEASE);
  }

  CadenceEffectKind mKind = CadenceEffectKindChannelEQ;
  cadence::ChannelEQ mChannelEQ;
  cadence::Compressor mCompressor;
  cadence::Reverb mReverb;
  cadence::Delay mDelay;
  cadence::RetroSynth mSynth;
  cadence::DrumMachine mDrums;
  cadence::Sampler mSampler;
  cadence::NoiseGate mGate;
  cadence::TransientShaper mShaper;
  cadence::Maximizer mMaximizer;
  cadence::DeEsser mDeEsser;
  cadence::Saturation mSaturation;
  cadence::Doubler mDoubler;
  cadence::ConvolutionReverb mConvolution;
  cadence::VocalStrip mVocalStrip;
  cadence::SessionDrummer mDrummer;
  cadence::Mastering mMastering;
  cadence::Chorus mChorus;
  cadence::Flanger mFlanger;
  cadence::Phaser mPhaser;
  cadence::Tremolo mTremolo;
  cadence::Gain mGain;
  cadence::Tuner mTuner;
  cadence::MultibandCompressor mMultiband;
  cadence::ElectricPiano mElectricPiano;
  cadence::Organ mOrgan;
  AUHostTransportStateBlock mTransportStateBlock = nullptr;
  double mCycleBeat = -1, mPreviousCycleBeat = -1;
  AUEventSampleTime mCycleStart = 0, mLastBeatChange = -1'000'000'000;
  double mNextBeat = 0;
  bool mHasNextBeat = false;

  static constexpr uint32_t interfaceQueueSize = 64;
  std::array<uint32_t, interfaceQueueSize> mInterfaceQueue {};
  uint32_t mInterfaceWrite = 0, mInterfaceRead = 0;
  double mLastTempo = 120;
  float *mMeters = nullptr;

  float *mTapSamples = nullptr;
  uint32_t mTapCapacity = 0;
  uint32_t *mTapWritten = nullptr;
};
