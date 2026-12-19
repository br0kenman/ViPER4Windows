// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class SEn extends S {
  SEn([String locale = 'en']) : super(locale);

  @override
  String get master => 'Master';

  @override
  String get headphone => 'Headphone';

  @override
  String get speaker => 'Speaker';

  @override
  String get trayShow => 'Show';

  @override
  String get trayQuit => 'Quit';

  @override
  String get mode => 'Mode';

  @override
  String get frequency => 'Frequency';

  @override
  String get gain => 'Gain';

  @override
  String get strength => 'Strength';

  @override
  String get quality => 'Quality';

  @override
  String get depth => 'Depth';

  @override
  String get delay => 'Delay';

  @override
  String get preset => 'Preset';

  @override
  String get custom => 'Custom';

  @override
  String get file => 'File';

  @override
  String get none => 'None';

  @override
  String get cancel => 'Cancel';

  @override
  String get save => 'Save';

  @override
  String get load => 'Load';

  @override
  String get delete => 'Delete';

  @override
  String get update => 'Update';

  @override
  String get importBtn => 'Import';

  @override
  String get on => 'On';

  @override
  String get off => 'Off';

  @override
  String get mild => 'Mild';

  @override
  String get medium => 'Medium';

  @override
  String get strong => 'Strong';

  @override
  String get presetName => 'Preset name';

  @override
  String errorGeneric(String message) {
    return 'Error: $message';
  }

  @override
  String get outputGain => 'Output Gain';

  @override
  String get outputPan => 'Output Pan';

  @override
  String get panCenter => 'Center';

  @override
  String panRight(int value) {
    return 'R $value';
  }

  @override
  String panLeft(int value) {
    return 'L $value';
  }

  @override
  String get thresholdLimit => 'Threshold Limit';

  @override
  String get playbackGainControl => 'Playback Gain Control';

  @override
  String get maxGain => 'Max Gain';

  @override
  String get outputThreshold => 'Output Threshold';

  @override
  String get viperDdc => 'ViPER-DDC';

  @override
  String get importDdcProfile => 'Import DDC Profile';

  @override
  String get convolver => 'Convolver';

  @override
  String get importConvolverKernel => 'Import Convolver Kernel';

  @override
  String get crossChannel => 'Cross Channel';

  @override
  String get speakerOptimization => 'Speaker Optimization';

  @override
  String get bands => 'Bands';

  @override
  String get resetToFlat => 'Reset to Flat';

  @override
  String get pageTone => 'Tone';

  @override
  String get viperBass => 'ViPER Bass';

  @override
  String get bassNatural => 'Natural';

  @override
  String get bassPureBass => 'Pure Bass';

  @override
  String get bassSubwoofer => 'Subwoofer';

  @override
  String get antiPop => 'Fade-in';

  @override
  String get viperBassMono => 'ViPER Bass Mono';

  @override
  String get viperClarity => 'ViPER Clarity';

  @override
  String get clarityNatural => 'Natural';

  @override
  String get clarityOZone => 'OZone';

  @override
  String get clarityXHiFi => 'XHiFi';

  @override
  String get spectrumExtension => 'Spectrum Extension';

  @override
  String get exciter => 'Exciter';

  @override
  String get tubeSimulator => 'Tube Simulator (6N1J)';

  @override
  String get analogX => 'AnalogX';

  @override
  String get pageSpatial => 'Spatial';

  @override
  String get fieldSurround => 'Field Surround';

  @override
  String get widening => 'Widening';

  @override
  String get midImage => 'Mid Image';

  @override
  String get differentialSurround => 'Differential Surround';

  @override
  String get diffSurroundReverse => 'Reverse';

  @override
  String get headphoneSurroundPlus => 'Headphone Surround+';

  @override
  String get reverberation => 'Reverberation';

  @override
  String get roomSize => 'Room Size';

  @override
  String get width => 'Width';

  @override
  String get dampening => 'Dampening';

  @override
  String get wetSignal => 'Wet Signal';

  @override
  String get drySignal => 'Dry Signal';

  @override
  String get auditorySystemProtection => 'Auditory System Protection';

  @override
  String get dynamicSystem => 'Dynamic System';

  @override
  String get xLowFreq => 'X Low Freq';

  @override
  String get xHighFreq => 'X High Freq';

  @override
  String get yLowFreq => 'Y Low Freq';

  @override
  String get yHighFreq => 'Y High Freq';

  @override
  String get sideGainLow => 'Side Gain Low';

  @override
  String get sideGainHigh => 'Side Gain High';

  @override
  String get saveDsPreset => 'Save DS Preset';

  @override
  String get fetCompressor => 'FET Compressor';

  @override
  String get threshold => 'Threshold';

  @override
  String get ratio => 'Ratio';

  @override
  String get autoKnee => 'Auto Knee';

  @override
  String get knee => 'Knee';

  @override
  String get kneeMulti => 'Knee Multi';

  @override
  String get autoGain => 'Auto Gain';

  @override
  String get autoAttack => 'Auto Attack';

  @override
  String get attack => 'Attack';

  @override
  String get maxAttack => 'Max Attack';

  @override
  String get autoRelease => 'Auto Release';

  @override
  String get release => 'Release';

  @override
  String get maxRelease => 'Max Release';

  @override
  String get crest => 'Crest';

  @override
  String get adapt => 'Adapt';

  @override
  String get noClip => 'No Clip';

  @override
  String get pagePresets => 'Presets';

  @override
  String get selectPreset => 'Select preset...';

  @override
  String presetLoadedTo(String name, String target) {
    return 'Loaded \"$name\" to $target';
  }

  @override
  String get pageDriverStatus => 'Driver Status';

  @override
  String get apoStatus => 'APO Status';

  @override
  String get driver => 'Driver';

  @override
  String get installed => 'Installed';

  @override
  String get notFound => 'Not Found';

  @override
  String get streaming => 'Streaming';

  @override
  String get active => 'Active';

  @override
  String get inactive => 'Inactive';

  @override
  String get samplingRate => 'Sampling Rate';

  @override
  String get unknown => 'Unknown';

  @override
  String get masterEnable => 'Master Enable';

  @override
  String get fxMode => 'FX Mode';

  @override
  String get audioEndpoints => 'Audio Endpoints';

  @override
  String get registerAll => 'Register All';

  @override
  String get noEndpointsFound => 'No active render endpoints found.';

  @override
  String get viperRegistered => 'ViPER registered';

  @override
  String get notRegistered => 'Not registered';

  @override
  String get unregister => 'Unregister';

  @override
  String get register => 'Register';

  @override
  String get registerAllSuccess =>
      'Registered on all endpoints. Audio service restarted. Reboot if effects do not work.';

  @override
  String get registrationFailed => 'Registration failed.';

  @override
  String get registerSingleSuccess =>
      'Registered. Audio service restarted. Reboot if effects do not work.';

  @override
  String get unregisterSuccess =>
      'Unregistered. Audio service restarted. Reboot if effects persist.';

  @override
  String get unregistrationFailed => 'Unregistration failed.';

  @override
  String get driverInformation => 'Driver Information';

  @override
  String get version => 'Version';

  @override
  String get architecture => 'Architecture';

  @override
  String get apoType => 'APO Type';

  @override
  String get ipc => 'IPC';

  @override
  String get sharedMemory => 'Shared Memory';

  @override
  String get mfxComponent => 'MFX (Component)';

  @override
  String get startAtBoot => 'Start at Boot';

  @override
  String statusApoActive(int sampleRate) {
    return 'APO active ($sampleRate Hz)';
  }

  @override
  String get statusApoIdle => 'APO connected, idle';

  @override
  String get statusApoNotFound => 'APO not found';

  @override
  String get devicesTitle => 'Devices';

  @override
  String get deviceLabelType => 'Type';

  @override
  String get deviceLabelId => 'Device ID';

  @override
  String get deviceLabelLastUsed => 'Last Used';

  @override
  String get deviceRenameTitle => 'Rename Device';

  @override
  String get presetRenameTitle => 'Rename Preset';

  @override
  String get deviceRenameHint => 'Device name';

  @override
  String get deviceNoDevices => 'No saved devices';

  @override
  String get wetDryMix => 'Wet/Dry';

  @override
  String get lpCutoff => 'LP Cutoff';

  @override
  String get multibandCompressor => 'Multiband Compressor';

  @override
  String get band => 'Band';

  @override
  String get crossover => 'Crossover';

  @override
  String get bandEnabled => 'Enable';

  @override
  String get dynamicEq => 'Dynamic EQ';

  @override
  String get deleteBandTitle => 'Delete Band';

  @override
  String deleteBandContent(int band) {
    return 'Delete band $band?';
  }

  @override
  String get stereoImager => 'Stereo Imager';

  @override
  String get lowWidth => 'Low Width';

  @override
  String get midWidth => 'Mid Width';

  @override
  String get highWidth => 'High Width';

  @override
  String get lowCrossover => 'Low X-over';

  @override
  String get highCrossover => 'High X-over';

  @override
  String get lufsTargeting => 'LUFS Targeting';

  @override
  String get target => 'Target';

  @override
  String get psychoBass => 'Psychoacoustic Bass';

  @override
  String get cutoff => 'Cutoff';

  @override
  String get intensity => 'Intensity';

  @override
  String get harmonicOrder => 'Harmonics';

  @override
  String get originalLevel => 'Original';

  @override
  String get speed => 'Speed';

  @override
  String get speedSlow => 'Slow';

  @override
  String get speedMedium => 'Medium';

  @override
  String get speedFast => 'Fast';

  @override
  String get filterType => 'Filter';

  @override
  String get lowShelf => 'Low Shelf';

  @override
  String get highShelf => 'High Shelf';

  @override
  String get eqPresetAcoustic => 'Acoustic';

  @override
  String get eqPresetBassBooster => 'Bass Booster';

  @override
  String get eqPresetBassReducer => 'Bass Reducer';

  @override
  String get eqPresetClassical => 'Classical';

  @override
  String get eqPresetDeep => 'Deep';

  @override
  String get eqPresetFlat => 'Flat';

  @override
  String get eqPresetRnb => 'R&B';

  @override
  String get eqPresetRock => 'Rock';

  @override
  String get eqPresetSmallSpeakers => 'Small Speakers';

  @override
  String get eqPresetTrebleBooster => 'Treble Booster';

  @override
  String get eqPresetTrebleReducer => 'Treble Reducer';

  @override
  String get eqPresetVocalBooster => 'Vocal Booster';

  @override
  String get dsDeviceExtremeHeadphoneV2 => 'Extreme Headphone (v2)';

  @override
  String get dsDeviceHighEndHeadphoneV2 => 'High-End Headphone (v2)';

  @override
  String get dsDeviceCommonHeadphoneV2 => 'Common Headphone (v2)';

  @override
  String get dsDeviceLowEndHeadphoneV2 => 'Low-End Headphone (v2)';

  @override
  String get dsDeviceCommonEarphoneV2 => 'Common Earphone (v2)';

  @override
  String get dsDeviceExtremeHeadphoneV1 => 'Extreme Headphone (v1)';

  @override
  String get dsDeviceHighEndHeadphoneV1 => 'High-End Headphone (v1)';

  @override
  String get dsDeviceCommonHeadphoneV1 => 'Common Headphone (v1)';

  @override
  String get dsDeviceCommonEarphoneV1 => 'Common Earphone (v1)';
}
