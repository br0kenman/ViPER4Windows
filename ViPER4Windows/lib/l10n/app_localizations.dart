import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of S
/// returned by `S.of(context)`.
///
/// Applications need to include `S.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: S.localizationsDelegates,
///   supportedLocales: S.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the S.supportedLocales
/// property.
abstract class S {
  S(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static S? of(BuildContext context) {
    return Localizations.of<S>(context, S);
  }

  static const LocalizationsDelegate<S> delegate = _SDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegates.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        ...GlobalMaterialLocalizations.delegates,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[Locale('en')];

  /// No description provided for @master.
  ///
  /// In en, this message translates to:
  /// **'Master'**
  String get master;

  /// No description provided for @headphone.
  ///
  /// In en, this message translates to:
  /// **'Headphone'**
  String get headphone;

  /// No description provided for @speaker.
  ///
  /// In en, this message translates to:
  /// **'Speaker'**
  String get speaker;

  /// No description provided for @trayShow.
  ///
  /// In en, this message translates to:
  /// **'Show'**
  String get trayShow;

  /// No description provided for @trayQuit.
  ///
  /// In en, this message translates to:
  /// **'Quit'**
  String get trayQuit;

  /// No description provided for @mode.
  ///
  /// In en, this message translates to:
  /// **'Mode'**
  String get mode;

  /// No description provided for @frequency.
  ///
  /// In en, this message translates to:
  /// **'Frequency'**
  String get frequency;

  /// No description provided for @gain.
  ///
  /// In en, this message translates to:
  /// **'Gain'**
  String get gain;

  /// No description provided for @strength.
  ///
  /// In en, this message translates to:
  /// **'Strength'**
  String get strength;

  /// No description provided for @quality.
  ///
  /// In en, this message translates to:
  /// **'Quality'**
  String get quality;

  /// No description provided for @depth.
  ///
  /// In en, this message translates to:
  /// **'Depth'**
  String get depth;

  /// No description provided for @delay.
  ///
  /// In en, this message translates to:
  /// **'Delay'**
  String get delay;

  /// No description provided for @preset.
  ///
  /// In en, this message translates to:
  /// **'Preset'**
  String get preset;

  /// No description provided for @custom.
  ///
  /// In en, this message translates to:
  /// **'Custom'**
  String get custom;

  /// No description provided for @file.
  ///
  /// In en, this message translates to:
  /// **'File'**
  String get file;

  /// No description provided for @none.
  ///
  /// In en, this message translates to:
  /// **'None'**
  String get none;

  /// No description provided for @cancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancel;

  /// No description provided for @save.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get save;

  /// No description provided for @load.
  ///
  /// In en, this message translates to:
  /// **'Load'**
  String get load;

  /// No description provided for @delete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get delete;

  /// No description provided for @update.
  ///
  /// In en, this message translates to:
  /// **'Update'**
  String get update;

  /// No description provided for @importBtn.
  ///
  /// In en, this message translates to:
  /// **'Import'**
  String get importBtn;

  /// No description provided for @on.
  ///
  /// In en, this message translates to:
  /// **'On'**
  String get on;

  /// No description provided for @off.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get off;

  /// No description provided for @mild.
  ///
  /// In en, this message translates to:
  /// **'Mild'**
  String get mild;

  /// No description provided for @medium.
  ///
  /// In en, this message translates to:
  /// **'Medium'**
  String get medium;

  /// No description provided for @strong.
  ///
  /// In en, this message translates to:
  /// **'Strong'**
  String get strong;

  /// No description provided for @presetName.
  ///
  /// In en, this message translates to:
  /// **'Preset name'**
  String get presetName;

  /// No description provided for @errorGeneric.
  ///
  /// In en, this message translates to:
  /// **'Error: {message}'**
  String errorGeneric(String message);

  /// No description provided for @outputGain.
  ///
  /// In en, this message translates to:
  /// **'Output Gain'**
  String get outputGain;

  /// No description provided for @outputPan.
  ///
  /// In en, this message translates to:
  /// **'Output Pan'**
  String get outputPan;

  /// No description provided for @panCenter.
  ///
  /// In en, this message translates to:
  /// **'Center'**
  String get panCenter;

  /// No description provided for @panRight.
  ///
  /// In en, this message translates to:
  /// **'R {value}'**
  String panRight(int value);

  /// No description provided for @panLeft.
  ///
  /// In en, this message translates to:
  /// **'L {value}'**
  String panLeft(int value);

  /// No description provided for @thresholdLimit.
  ///
  /// In en, this message translates to:
  /// **'Threshold Limit'**
  String get thresholdLimit;

  /// No description provided for @playbackGainControl.
  ///
  /// In en, this message translates to:
  /// **'Playback Gain Control'**
  String get playbackGainControl;

  /// No description provided for @maxGain.
  ///
  /// In en, this message translates to:
  /// **'Max Gain'**
  String get maxGain;

  /// No description provided for @outputThreshold.
  ///
  /// In en, this message translates to:
  /// **'Output Threshold'**
  String get outputThreshold;

  /// No description provided for @viperDdc.
  ///
  /// In en, this message translates to:
  /// **'ViPER-DDC'**
  String get viperDdc;

  /// No description provided for @importDdcProfile.
  ///
  /// In en, this message translates to:
  /// **'Import DDC Profile'**
  String get importDdcProfile;

  /// No description provided for @convolver.
  ///
  /// In en, this message translates to:
  /// **'Convolver'**
  String get convolver;

  /// No description provided for @importConvolverKernel.
  ///
  /// In en, this message translates to:
  /// **'Import Convolver Kernel'**
  String get importConvolverKernel;

  /// No description provided for @crossChannel.
  ///
  /// In en, this message translates to:
  /// **'Cross Channel'**
  String get crossChannel;

  /// No description provided for @speakerOptimization.
  ///
  /// In en, this message translates to:
  /// **'Speaker Optimization'**
  String get speakerOptimization;

  /// No description provided for @bands.
  ///
  /// In en, this message translates to:
  /// **'Bands'**
  String get bands;

  /// No description provided for @resetToFlat.
  ///
  /// In en, this message translates to:
  /// **'Reset to Flat'**
  String get resetToFlat;

  /// No description provided for @pageTone.
  ///
  /// In en, this message translates to:
  /// **'Tone'**
  String get pageTone;

  /// No description provided for @viperBass.
  ///
  /// In en, this message translates to:
  /// **'ViPER Bass'**
  String get viperBass;

  /// No description provided for @bassNatural.
  ///
  /// In en, this message translates to:
  /// **'Natural'**
  String get bassNatural;

  /// No description provided for @bassPureBass.
  ///
  /// In en, this message translates to:
  /// **'Pure Bass'**
  String get bassPureBass;

  /// No description provided for @bassSubwoofer.
  ///
  /// In en, this message translates to:
  /// **'Subwoofer'**
  String get bassSubwoofer;

  /// No description provided for @antiPop.
  ///
  /// In en, this message translates to:
  /// **'Fade-in'**
  String get antiPop;

  /// No description provided for @viperBassMono.
  ///
  /// In en, this message translates to:
  /// **'ViPER Bass Mono'**
  String get viperBassMono;

  /// No description provided for @viperClarity.
  ///
  /// In en, this message translates to:
  /// **'ViPER Clarity'**
  String get viperClarity;

  /// No description provided for @clarityNatural.
  ///
  /// In en, this message translates to:
  /// **'Natural'**
  String get clarityNatural;

  /// No description provided for @clarityOZone.
  ///
  /// In en, this message translates to:
  /// **'OZone'**
  String get clarityOZone;

  /// No description provided for @clarityXHiFi.
  ///
  /// In en, this message translates to:
  /// **'XHiFi'**
  String get clarityXHiFi;

  /// No description provided for @spectrumExtension.
  ///
  /// In en, this message translates to:
  /// **'Spectrum Extension'**
  String get spectrumExtension;

  /// No description provided for @exciter.
  ///
  /// In en, this message translates to:
  /// **'Exciter'**
  String get exciter;

  /// No description provided for @tubeSimulator.
  ///
  /// In en, this message translates to:
  /// **'Tube Simulator (6N1J)'**
  String get tubeSimulator;

  /// No description provided for @analogX.
  ///
  /// In en, this message translates to:
  /// **'AnalogX'**
  String get analogX;

  /// No description provided for @pageSpatial.
  ///
  /// In en, this message translates to:
  /// **'Spatial'**
  String get pageSpatial;

  /// No description provided for @fieldSurround.
  ///
  /// In en, this message translates to:
  /// **'Field Surround'**
  String get fieldSurround;

  /// No description provided for @widening.
  ///
  /// In en, this message translates to:
  /// **'Widening'**
  String get widening;

  /// No description provided for @midImage.
  ///
  /// In en, this message translates to:
  /// **'Mid Image'**
  String get midImage;

  /// No description provided for @differentialSurround.
  ///
  /// In en, this message translates to:
  /// **'Differential Surround'**
  String get differentialSurround;

  /// No description provided for @diffSurroundReverse.
  ///
  /// In en, this message translates to:
  /// **'Reverse'**
  String get diffSurroundReverse;

  /// No description provided for @headphoneSurroundPlus.
  ///
  /// In en, this message translates to:
  /// **'Headphone Surround+'**
  String get headphoneSurroundPlus;

  /// No description provided for @reverberation.
  ///
  /// In en, this message translates to:
  /// **'Reverberation'**
  String get reverberation;

  /// No description provided for @roomSize.
  ///
  /// In en, this message translates to:
  /// **'Room Size'**
  String get roomSize;

  /// No description provided for @width.
  ///
  /// In en, this message translates to:
  /// **'Width'**
  String get width;

  /// No description provided for @dampening.
  ///
  /// In en, this message translates to:
  /// **'Dampening'**
  String get dampening;

  /// No description provided for @wetSignal.
  ///
  /// In en, this message translates to:
  /// **'Wet Signal'**
  String get wetSignal;

  /// No description provided for @drySignal.
  ///
  /// In en, this message translates to:
  /// **'Dry Signal'**
  String get drySignal;

  /// No description provided for @auditorySystemProtection.
  ///
  /// In en, this message translates to:
  /// **'Auditory System Protection'**
  String get auditorySystemProtection;

  /// No description provided for @dynamicSystem.
  ///
  /// In en, this message translates to:
  /// **'Dynamic System'**
  String get dynamicSystem;

  /// No description provided for @xLowFreq.
  ///
  /// In en, this message translates to:
  /// **'X Low Freq'**
  String get xLowFreq;

  /// No description provided for @xHighFreq.
  ///
  /// In en, this message translates to:
  /// **'X High Freq'**
  String get xHighFreq;

  /// No description provided for @yLowFreq.
  ///
  /// In en, this message translates to:
  /// **'Y Low Freq'**
  String get yLowFreq;

  /// No description provided for @yHighFreq.
  ///
  /// In en, this message translates to:
  /// **'Y High Freq'**
  String get yHighFreq;

  /// No description provided for @sideGainLow.
  ///
  /// In en, this message translates to:
  /// **'Side Gain Low'**
  String get sideGainLow;

  /// No description provided for @sideGainHigh.
  ///
  /// In en, this message translates to:
  /// **'Side Gain High'**
  String get sideGainHigh;

  /// No description provided for @saveDsPreset.
  ///
  /// In en, this message translates to:
  /// **'Save DS Preset'**
  String get saveDsPreset;

  /// No description provided for @fetCompressor.
  ///
  /// In en, this message translates to:
  /// **'FET Compressor'**
  String get fetCompressor;

  /// No description provided for @threshold.
  ///
  /// In en, this message translates to:
  /// **'Threshold'**
  String get threshold;

  /// No description provided for @ratio.
  ///
  /// In en, this message translates to:
  /// **'Ratio'**
  String get ratio;

  /// No description provided for @autoKnee.
  ///
  /// In en, this message translates to:
  /// **'Auto Knee'**
  String get autoKnee;

  /// No description provided for @knee.
  ///
  /// In en, this message translates to:
  /// **'Knee'**
  String get knee;

  /// No description provided for @kneeMulti.
  ///
  /// In en, this message translates to:
  /// **'Knee Multi'**
  String get kneeMulti;

  /// No description provided for @autoGain.
  ///
  /// In en, this message translates to:
  /// **'Auto Gain'**
  String get autoGain;

  /// No description provided for @autoAttack.
  ///
  /// In en, this message translates to:
  /// **'Auto Attack'**
  String get autoAttack;

  /// No description provided for @attack.
  ///
  /// In en, this message translates to:
  /// **'Attack'**
  String get attack;

  /// No description provided for @maxAttack.
  ///
  /// In en, this message translates to:
  /// **'Max Attack'**
  String get maxAttack;

  /// No description provided for @autoRelease.
  ///
  /// In en, this message translates to:
  /// **'Auto Release'**
  String get autoRelease;

  /// No description provided for @release.
  ///
  /// In en, this message translates to:
  /// **'Release'**
  String get release;

  /// No description provided for @maxRelease.
  ///
  /// In en, this message translates to:
  /// **'Max Release'**
  String get maxRelease;

  /// No description provided for @crest.
  ///
  /// In en, this message translates to:
  /// **'Crest'**
  String get crest;

  /// No description provided for @adapt.
  ///
  /// In en, this message translates to:
  /// **'Adapt'**
  String get adapt;

  /// No description provided for @noClip.
  ///
  /// In en, this message translates to:
  /// **'No Clip'**
  String get noClip;

  /// No description provided for @pagePresets.
  ///
  /// In en, this message translates to:
  /// **'Presets'**
  String get pagePresets;

  /// No description provided for @selectPreset.
  ///
  /// In en, this message translates to:
  /// **'Select preset...'**
  String get selectPreset;

  /// No description provided for @presetLoadedTo.
  ///
  /// In en, this message translates to:
  /// **'Loaded \"{name}\" to {target}'**
  String presetLoadedTo(String name, String target);

  /// No description provided for @pageDriverStatus.
  ///
  /// In en, this message translates to:
  /// **'Driver Status'**
  String get pageDriverStatus;

  /// No description provided for @apoStatus.
  ///
  /// In en, this message translates to:
  /// **'APO Status'**
  String get apoStatus;

  /// No description provided for @driver.
  ///
  /// In en, this message translates to:
  /// **'Driver'**
  String get driver;

  /// No description provided for @installed.
  ///
  /// In en, this message translates to:
  /// **'Installed'**
  String get installed;

  /// No description provided for @notFound.
  ///
  /// In en, this message translates to:
  /// **'Not Found'**
  String get notFound;

  /// No description provided for @streaming.
  ///
  /// In en, this message translates to:
  /// **'Streaming'**
  String get streaming;

  /// No description provided for @active.
  ///
  /// In en, this message translates to:
  /// **'Active'**
  String get active;

  /// No description provided for @inactive.
  ///
  /// In en, this message translates to:
  /// **'Inactive'**
  String get inactive;

  /// No description provided for @samplingRate.
  ///
  /// In en, this message translates to:
  /// **'Sampling Rate'**
  String get samplingRate;

  /// No description provided for @unknown.
  ///
  /// In en, this message translates to:
  /// **'Unknown'**
  String get unknown;

  /// No description provided for @masterEnable.
  ///
  /// In en, this message translates to:
  /// **'Master Enable'**
  String get masterEnable;

  /// No description provided for @fxMode.
  ///
  /// In en, this message translates to:
  /// **'FX Mode'**
  String get fxMode;

  /// No description provided for @audioEndpoints.
  ///
  /// In en, this message translates to:
  /// **'Audio Endpoints'**
  String get audioEndpoints;

  /// No description provided for @registerAll.
  ///
  /// In en, this message translates to:
  /// **'Register All'**
  String get registerAll;

  /// No description provided for @noEndpointsFound.
  ///
  /// In en, this message translates to:
  /// **'No active render endpoints found.'**
  String get noEndpointsFound;

  /// No description provided for @viperRegistered.
  ///
  /// In en, this message translates to:
  /// **'ViPER registered'**
  String get viperRegistered;

  /// No description provided for @notRegistered.
  ///
  /// In en, this message translates to:
  /// **'Not registered'**
  String get notRegistered;

  /// No description provided for @unregister.
  ///
  /// In en, this message translates to:
  /// **'Unregister'**
  String get unregister;

  /// No description provided for @register.
  ///
  /// In en, this message translates to:
  /// **'Register'**
  String get register;

  /// No description provided for @registerAllSuccess.
  ///
  /// In en, this message translates to:
  /// **'Registered on all endpoints. Audio service restarted. Reboot if effects do not work.'**
  String get registerAllSuccess;

  /// No description provided for @registrationFailed.
  ///
  /// In en, this message translates to:
  /// **'Registration failed.'**
  String get registrationFailed;

  /// No description provided for @registerSingleSuccess.
  ///
  /// In en, this message translates to:
  /// **'Registered. Audio service restarted. Reboot if effects do not work.'**
  String get registerSingleSuccess;

  /// No description provided for @unregisterSuccess.
  ///
  /// In en, this message translates to:
  /// **'Unregistered. Audio service restarted. Reboot if effects persist.'**
  String get unregisterSuccess;

  /// No description provided for @unregistrationFailed.
  ///
  /// In en, this message translates to:
  /// **'Unregistration failed.'**
  String get unregistrationFailed;

  /// No description provided for @driverInformation.
  ///
  /// In en, this message translates to:
  /// **'Driver Information'**
  String get driverInformation;

  /// No description provided for @version.
  ///
  /// In en, this message translates to:
  /// **'Version'**
  String get version;

  /// No description provided for @architecture.
  ///
  /// In en, this message translates to:
  /// **'Architecture'**
  String get architecture;

  /// No description provided for @apoType.
  ///
  /// In en, this message translates to:
  /// **'APO Type'**
  String get apoType;

  /// No description provided for @ipc.
  ///
  /// In en, this message translates to:
  /// **'IPC'**
  String get ipc;

  /// No description provided for @sharedMemory.
  ///
  /// In en, this message translates to:
  /// **'Shared Memory'**
  String get sharedMemory;

  /// No description provided for @mfxComponent.
  ///
  /// In en, this message translates to:
  /// **'MFX (Component)'**
  String get mfxComponent;

  /// No description provided for @startAtBoot.
  ///
  /// In en, this message translates to:
  /// **'Start at Boot'**
  String get startAtBoot;

  /// No description provided for @statusApoActive.
  ///
  /// In en, this message translates to:
  /// **'APO active ({sampleRate} Hz)'**
  String statusApoActive(int sampleRate);

  /// No description provided for @statusApoIdle.
  ///
  /// In en, this message translates to:
  /// **'APO connected, idle'**
  String get statusApoIdle;

  /// No description provided for @statusApoNotFound.
  ///
  /// In en, this message translates to:
  /// **'APO not found'**
  String get statusApoNotFound;

  /// No description provided for @devicesTitle.
  ///
  /// In en, this message translates to:
  /// **'Devices'**
  String get devicesTitle;

  /// No description provided for @deviceLabelType.
  ///
  /// In en, this message translates to:
  /// **'Type'**
  String get deviceLabelType;

  /// No description provided for @deviceLabelId.
  ///
  /// In en, this message translates to:
  /// **'Device ID'**
  String get deviceLabelId;

  /// No description provided for @deviceLabelLastUsed.
  ///
  /// In en, this message translates to:
  /// **'Last Used'**
  String get deviceLabelLastUsed;

  /// No description provided for @deviceRenameTitle.
  ///
  /// In en, this message translates to:
  /// **'Rename Device'**
  String get deviceRenameTitle;

  /// No description provided for @presetRenameTitle.
  ///
  /// In en, this message translates to:
  /// **'Rename Preset'**
  String get presetRenameTitle;

  /// No description provided for @deviceRenameHint.
  ///
  /// In en, this message translates to:
  /// **'Device name'**
  String get deviceRenameHint;

  /// No description provided for @deviceNoDevices.
  ///
  /// In en, this message translates to:
  /// **'No saved devices'**
  String get deviceNoDevices;

  /// No description provided for @wetDryMix.
  ///
  /// In en, this message translates to:
  /// **'Wet/Dry'**
  String get wetDryMix;

  /// No description provided for @lpCutoff.
  ///
  /// In en, this message translates to:
  /// **'LP Cutoff'**
  String get lpCutoff;

  /// No description provided for @multibandCompressor.
  ///
  /// In en, this message translates to:
  /// **'Multiband Compressor'**
  String get multibandCompressor;

  /// No description provided for @band.
  ///
  /// In en, this message translates to:
  /// **'Band'**
  String get band;

  /// No description provided for @crossover.
  ///
  /// In en, this message translates to:
  /// **'Crossover'**
  String get crossover;

  /// No description provided for @bandEnabled.
  ///
  /// In en, this message translates to:
  /// **'Enable'**
  String get bandEnabled;

  /// No description provided for @dynamicEq.
  ///
  /// In en, this message translates to:
  /// **'Dynamic EQ'**
  String get dynamicEq;

  /// No description provided for @deleteBandTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete Band'**
  String get deleteBandTitle;

  /// No description provided for @deleteBandContent.
  ///
  /// In en, this message translates to:
  /// **'Delete band {band}?'**
  String deleteBandContent(int band);

  /// No description provided for @stereoImager.
  ///
  /// In en, this message translates to:
  /// **'Stereo Imager'**
  String get stereoImager;

  /// No description provided for @lowWidth.
  ///
  /// In en, this message translates to:
  /// **'Low Width'**
  String get lowWidth;

  /// No description provided for @midWidth.
  ///
  /// In en, this message translates to:
  /// **'Mid Width'**
  String get midWidth;

  /// No description provided for @highWidth.
  ///
  /// In en, this message translates to:
  /// **'High Width'**
  String get highWidth;

  /// No description provided for @lowCrossover.
  ///
  /// In en, this message translates to:
  /// **'Low X-over'**
  String get lowCrossover;

  /// No description provided for @highCrossover.
  ///
  /// In en, this message translates to:
  /// **'High X-over'**
  String get highCrossover;

  /// No description provided for @lufsTargeting.
  ///
  /// In en, this message translates to:
  /// **'LUFS Targeting'**
  String get lufsTargeting;

  /// No description provided for @target.
  ///
  /// In en, this message translates to:
  /// **'Target'**
  String get target;

  /// No description provided for @psychoBass.
  ///
  /// In en, this message translates to:
  /// **'Psychoacoustic Bass'**
  String get psychoBass;

  /// No description provided for @cutoff.
  ///
  /// In en, this message translates to:
  /// **'Cutoff'**
  String get cutoff;

  /// No description provided for @intensity.
  ///
  /// In en, this message translates to:
  /// **'Intensity'**
  String get intensity;

  /// No description provided for @harmonicOrder.
  ///
  /// In en, this message translates to:
  /// **'Harmonics'**
  String get harmonicOrder;

  /// No description provided for @originalLevel.
  ///
  /// In en, this message translates to:
  /// **'Original'**
  String get originalLevel;

  /// No description provided for @speed.
  ///
  /// In en, this message translates to:
  /// **'Speed'**
  String get speed;

  /// No description provided for @speedSlow.
  ///
  /// In en, this message translates to:
  /// **'Slow'**
  String get speedSlow;

  /// No description provided for @speedMedium.
  ///
  /// In en, this message translates to:
  /// **'Medium'**
  String get speedMedium;

  /// No description provided for @speedFast.
  ///
  /// In en, this message translates to:
  /// **'Fast'**
  String get speedFast;

  /// No description provided for @filterType.
  ///
  /// In en, this message translates to:
  /// **'Filter'**
  String get filterType;

  /// No description provided for @lowShelf.
  ///
  /// In en, this message translates to:
  /// **'Low Shelf'**
  String get lowShelf;

  /// No description provided for @highShelf.
  ///
  /// In en, this message translates to:
  /// **'High Shelf'**
  String get highShelf;

  /// No description provided for @eqPresetAcoustic.
  ///
  /// In en, this message translates to:
  /// **'Acoustic'**
  String get eqPresetAcoustic;

  /// No description provided for @eqPresetBassBooster.
  ///
  /// In en, this message translates to:
  /// **'Bass Booster'**
  String get eqPresetBassBooster;

  /// No description provided for @eqPresetBassReducer.
  ///
  /// In en, this message translates to:
  /// **'Bass Reducer'**
  String get eqPresetBassReducer;

  /// No description provided for @eqPresetClassical.
  ///
  /// In en, this message translates to:
  /// **'Classical'**
  String get eqPresetClassical;

  /// No description provided for @eqPresetDeep.
  ///
  /// In en, this message translates to:
  /// **'Deep'**
  String get eqPresetDeep;

  /// No description provided for @eqPresetFlat.
  ///
  /// In en, this message translates to:
  /// **'Flat'**
  String get eqPresetFlat;

  /// No description provided for @eqPresetRnb.
  ///
  /// In en, this message translates to:
  /// **'R&B'**
  String get eqPresetRnb;

  /// No description provided for @eqPresetRock.
  ///
  /// In en, this message translates to:
  /// **'Rock'**
  String get eqPresetRock;

  /// No description provided for @eqPresetSmallSpeakers.
  ///
  /// In en, this message translates to:
  /// **'Small Speakers'**
  String get eqPresetSmallSpeakers;

  /// No description provided for @eqPresetTrebleBooster.
  ///
  /// In en, this message translates to:
  /// **'Treble Booster'**
  String get eqPresetTrebleBooster;

  /// No description provided for @eqPresetTrebleReducer.
  ///
  /// In en, this message translates to:
  /// **'Treble Reducer'**
  String get eqPresetTrebleReducer;

  /// No description provided for @eqPresetVocalBooster.
  ///
  /// In en, this message translates to:
  /// **'Vocal Booster'**
  String get eqPresetVocalBooster;

  /// No description provided for @dsDeviceExtremeHeadphoneV2.
  ///
  /// In en, this message translates to:
  /// **'Extreme Headphone (v2)'**
  String get dsDeviceExtremeHeadphoneV2;

  /// No description provided for @dsDeviceHighEndHeadphoneV2.
  ///
  /// In en, this message translates to:
  /// **'High-End Headphone (v2)'**
  String get dsDeviceHighEndHeadphoneV2;

  /// No description provided for @dsDeviceCommonHeadphoneV2.
  ///
  /// In en, this message translates to:
  /// **'Common Headphone (v2)'**
  String get dsDeviceCommonHeadphoneV2;

  /// No description provided for @dsDeviceLowEndHeadphoneV2.
  ///
  /// In en, this message translates to:
  /// **'Low-End Headphone (v2)'**
  String get dsDeviceLowEndHeadphoneV2;

  /// No description provided for @dsDeviceCommonEarphoneV2.
  ///
  /// In en, this message translates to:
  /// **'Common Earphone (v2)'**
  String get dsDeviceCommonEarphoneV2;

  /// No description provided for @dsDeviceExtremeHeadphoneV1.
  ///
  /// In en, this message translates to:
  /// **'Extreme Headphone (v1)'**
  String get dsDeviceExtremeHeadphoneV1;

  /// No description provided for @dsDeviceHighEndHeadphoneV1.
  ///
  /// In en, this message translates to:
  /// **'High-End Headphone (v1)'**
  String get dsDeviceHighEndHeadphoneV1;

  /// No description provided for @dsDeviceCommonHeadphoneV1.
  ///
  /// In en, this message translates to:
  /// **'Common Headphone (v1)'**
  String get dsDeviceCommonHeadphoneV1;

  /// No description provided for @dsDeviceCommonEarphoneV1.
  ///
  /// In en, this message translates to:
  /// **'Common Earphone (v1)'**
  String get dsDeviceCommonEarphoneV1;
}

class _SDelegate extends LocalizationsDelegate<S> {
  const _SDelegate();

  @override
  Future<S> load(Locale locale) {
    return SynchronousFuture<S>(lookupS(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en'].contains(locale.languageCode);

  @override
  bool shouldReload(_SDelegate old) => false;
}

S lookupS(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return SEn();
  }

  throw FlutterError(
    'S.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
