SHELL     = cmd.exe
MSBUILD  ?= MSBuild
FLUTTER  ?= flutter
ISCC     ?= ISCC
APO_PROJ  = ViPER4WindowsAPO\ViPER4WindowsAPO.vcxproj
ISS_FILE  = Installer\ViPER4Windows.iss
UI_DIR    = ViPER4Windows

VERSION_NAME ?= 2.1.2
VERSION_CODE ?= 261227
ARCH         ?= x64
MSBUILD_PLAT  = $(if $(filter arm64 ARM64,$(ARCH)),ARM64,x64)

.PHONY: all app driver installer clean l10n assets

all: installer

driver:
	$(MSBUILD) $(APO_PROJ) /p:Configuration=Release /p:Platform=$(MSBUILD_PLAT) /p:ViperVersionCode=$(VERSION_CODE) /p:ViperVersionName=$(VERSION_NAME) /m /v:minimal

l10n:
	cd $(UI_DIR) && $(FLUTTER) gen-l10n

assets:
	copy /y $(UI_DIR)\assets\app_icon.ico $(UI_DIR)\windows\runner\resources\app_icon.ico

app: l10n assets
	@set "V4W_VER=$(VERSION_NAME)" && powershell -NoProfile -Command "$$v = $$env:V4W_VER; (Get-Content '$(UI_DIR)\pubspec.yaml') -replace '^version: .*', ('version: ' + $$v) | Set-Content '$(UI_DIR)\pubspec.yaml'"
	cd $(UI_DIR) && $(FLUTTER) clean && $(FLUTTER) pub get && $(FLUTTER) build windows --release

installer: driver app
	$(ISCC) /DMyArch=$(ARCH) /DMyAppVersion=$(VERSION_NAME) $(ISS_FILE)

clean:
	cd $(UI_DIR) && $(FLUTTER) clean
	if exist ViPER4WindowsAPO\build rmdir /s /q ViPER4WindowsAPO\build
	if exist build\installer rmdir /s /q build\installer
