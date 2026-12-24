import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:viper4windows/models/shared_params.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/device_detection_service.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/widgets/wired_status_card.dart';

void main() {
  test(
    'Live Windows MMDevice detection reads wired DAC hardware format',
    () {
      final svc = DeviceDetectionService();
      final info = svc.detectActiveDeviceDetailed();
      // Print real hardware readout for verification log
      // ignore: avoid_print
      print(
        'LIVE ENDPOINT: name="${info.name}" | wired=${info.isWired} | bus=${info.busLabel} '
        '| codec=${info.codecLabel} | enum=${info.audioFormatEnum} | sr=${info.sampleRate} Hz '
        '| bits=${info.validBits}/${info.containerBits} | ch=${info.channels} (${info.channelMaskLabel}) '
        '| inf=${info.driverInf} | hw=${info.shortHardwareId} | form=${info.formFactorHex}',
      );
      expect(info.name.isNotEmpty, isTrue);
      expect(info.sampleRate, greaterThanOrEqualTo(44100));
      expect(info.validBits, greaterThanOrEqualTo(16));
      expect(info.channels, greaterThanOrEqualTo(1));
    },
    tags: const ['hardware'],
  );

  test('Wired-only classification strictly excludes Bluetooth and wireless', () {
    const bt1 = WiredDeviceInfo(
      id: '{1}',
      name: 'Sony WH-1000XM5',
      enumerator: 'BTHENUM',
      driverInf: 'btha2dp.inf',
      formFactor: 3,
    );
    const bt2 = WiredDeviceInfo(
      id: '{2}',
      name: 'AirPods Pro Hands-Free AG Audio',
      enumerator: 'BTHHFENUM',
      formFactor: 5,
    );
    const bt3 = WiredDeviceInfo(
      id: '{3}',
      name: 'Bluetooth Audio Device',
      enumerator: 'SWD',
      formFactor: 3,
    );
    const usbDac = WiredDeviceInfo(
      id: '{4}',
      name: 'Speakers (3- Cyberdrive Audio Driver)',
      enumerator: 'USB',
      driverInf: 'usbaudio2.inf',
      hardwareInstance: r'{1}.USB\VID_20B1&PID_305D&MI_00\6&A5341C9',
      formFactor: 1,
      formatTag: 0xFFFE,
      channels: 2,
      sampleRate: 192000,
      containerBits: 32,
      validBits: 24,
      channelMask: 0x3,
    );
    const hda = WiredDeviceInfo(
      id: '{5}',
      name: 'Headphones (Realtek(R) Audio)',
      enumerator: 'INTELAUDIO',
      formFactor: 3,
      isHeadphone: true,
    );

    expect(bt1.isWired, isFalse);
    expect(bt2.isWired, isFalse);
    expect(bt3.isWired, isFalse);
    expect(usbDac.isWired, isTrue);
    expect(usbDac.busLabel, 'USB Audio 2.0');
    expect(usbDac.codecLabel, 'PCM 24-in-32');
    expect(usbDac.audioFormatEnum, 'AUDIO_FORMAT_PCM_8_24_BIT');
    expect(usbDac.shortHardwareId, r'USB\VID_20B1&PID_305D&MI_00');
    expect(usbDac.nominalWireKbps(192000), closeTo(9216.0, 0.1));
    expect(usbDac.containerBusKbps(192000), closeTo(12288.0, 0.1));
    expect(hda.isWired, isTrue);
    expect(hda.busLabel, 'HD Audio · 3.5mm');
  });

  test('AudioPipelineSnapshot tracks idle, active PCM wire rate, CD rate, and Bluetooth endpoints honestly', () {
    const dac192 = WiredDeviceInfo(
      id: '{4}',
      name: 'Cyberdrive DAC',
      enumerator: 'USB',
      formatTag: 0xFFFE,
      channels: 2,
      sampleRate: 192000,
      containerBits: 32,
      validBits: 24,
    );

    // 1. Silent / Idle -> inactive, honest nominal PCM rate
    final idle = AudioPipelineSnapshot.compute(
      dac192,
      SharedStats(streamSampleRate: 192000, streamFlags: 0),
      192000,
    );
    expect(idle.active, isFalse);
    expect(idle.nominalPcmKbps, closeTo(9216.0, 0.1));

    // 2. Active 24-bit / 192 kHz stereo PCM -> honest nominal PCM rate
    final active192 = AudioPipelineSnapshot.compute(
      dac192,
      SharedStats(
        streamSampleRate: 192000,
        streamChannels: 2,
        streamFlags: 0x07,
        measuredFramesPerSec: 192000.0,
      ),
      192000,
    );
    expect(active192.active, isTrue);
    expect(active192.nominalPcmKbps, closeTo(9216.0, 0.2));

    // 3. 16-bit 44.1 kHz CD format -> nominal 1,411.2 kbps
    const cd = WiredDeviceInfo(
      id: '{5}',
      name: 'HD Audio',
      enumerator: 'HDAUDIO',
      formatTag: 1,
      channels: 2,
      sampleRate: 44100,
      containerBits: 16,
      validBits: 16,
    );
    final cdSnap = AudioPipelineSnapshot.compute(
      cd,
      SharedStats(
        streamSampleRate: 44100,
        streamChannels: 2,
        streamFlags: 0x07,
        measuredFramesPerSec: 44100.0,
      ),
      44100,
    );
    expect(cdSnap.active, isTrue);
    expect(cdSnap.nominalPcmKbps, closeTo(1411.2, 0.1));

    // 4. Bluetooth / Wireless endpoint -> NOT locked out, reports real WASAPI mix rate
    const bt = WiredDeviceInfo(
      id: '{6}',
      name: 'Sony WH-1000XM5',
      enumerator: 'BTHENUM',
      formatTag: 1,
      channels: 2,
      sampleRate: 48000,
      containerBits: 16,
      validBits: 16,
    );
    final btSnap = AudioPipelineSnapshot.compute(
      bt,
      SharedStats(
        streamSampleRate: 48000,
        streamChannels: 2,
        streamFlags: 0x05,
        measuredFramesPerSec: 48000.0,
      ),
      48000,
    );
    expect(bt.isWired, isFalse);
    expect(btSnap.active, isTrue);
    expect(btSnap.nominalPcmKbps, closeTo(1536.0, 0.2));
  });

  test('formatPipelineFlags matches SharedStats streamFlags bitmask 1:1', () {
    expect(
      formatPipelineFlags(SharedStats(streamFlags: 0x00), 0.0),
      'IDLE',
    );
    expect(
      formatPipelineFlags(SharedStats(streamFlags: 0x45), 10.0),
      'ACTIVE | FLOAT32_MIX | STD_BUFFER',
    );
    expect(
      formatPipelineFlags(SharedStats(streamFlags: 0x0F), 13.0),
      'ACTIVE | INPLACE | FLOAT32_MIX | DEEP_BUFFER',
    );
    expect(
      formatPipelineFlags(SharedStats(streamFlags: 0x15), 2.67),
      'ACTIVE | FLOAT32_MIX | LOW_LATENCY',
    );
    expect(
      formatPipelineFlags(SharedStats(streamFlags: 0x65), 10.0),
      'ACTIVE | FLOAT32_MIX | STD_BUFFER | BYPASS',
    );
  });

  test('SharedParamsSerializer scales FET & MBC kneeMulti 0..400 -> 0..100', () {
    final state = ViperState.forTest();
    addTearDown(state.dispose);
    state.active.fet.kneeMulti = 200; // 2.0x -> C++ value 0.50 -> *4 = 2.0x
    state.active.mbc.kneeMultis[0] = 400; // 4.0x -> C++ value 1.00 -> *4 = 4.0x
    state.active.mbc.kneeMultis[1] = 100; // 1.0x -> C++ value 0.25 -> *4 = 1.0x
    final bytes = SharedParamsSerializer.serialize(state);
    expect(
      bytes.getInt32(SharedParamsLayout.fetCompressorKneeMulti, Endian.little),
      50,
    );
    expect(
      bytes.getInt32(SharedParamsLayout.mbcKneeMultis, Endian.little),
      100,
    );
    expect(
      bytes.getInt32(SharedParamsLayout.mbcKneeMultis + 4, Endian.little),
      25,
    );
  });
}
