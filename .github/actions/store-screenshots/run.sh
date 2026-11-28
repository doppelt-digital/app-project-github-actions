#!/usr/bin/env bash
# Capture and frame store screenshots on a GitHub-hosted runner.
# CI_HOSTED_RUNNER and RUNNER_ENVIRONMENT are set by the action so ap-ci-quota
# does not bill the organization when a quota check runs inside the job.
set -euo pipefail

phase="${SCREENSHOT_PHASE:-all}"
case "$phase" in
  all) ;;
  build|capture)
    if [ "${SCREENSHOT_PLATFORM:-}" != android ]; then
      echo 'Split screenshot phases require SCREENSHOT_PLATFORM=android.' >&2
      exit 1
    fi
    ;;
  *) echo 'Unknown SCREENSHOT_PHASE.' >&2; exit 1 ;;
esac

if [ "${STORE_SCREENSHOTS_FORCE:-false}" != "true" ] && [ ! -f .doppelt-digital-create-new-screenshots ]; then
  echo "No screenshot trigger. Add .doppelt-digital-create-new-screenshots to capture."
  exit 0
fi

ROOT="$(pwd)"
PIPELINE_LIB_DIR="${RUNNER_TEMP:-/tmp}/app-project-pipelines"

ensure_pipeline_lib() {
  if [ -d "${PIPELINE_LIB_DIR}/frontend-template/static/test-goldens" ]; then
    return 0
  fi
  rm -rf "${PIPELINE_LIB_DIR}"
  git clone --depth 1 https://gitlab.com/doppelt-digital/app-project-pipelines.git "${PIPELINE_LIB_DIR}"
}

ensure_imagemagick() {
  if command -v magick >/dev/null 2>&1; then
    return 0
  fi
  if command -v apt-get >/dev/null 2>&1; then
    sudo apt-get update -qq
    sudo apt-get install -y -qq imagemagick
  elif command -v brew >/dev/null 2>&1; then
    brew install imagemagick
  else
    echo "ImageMagick is required for Frameit."
    exit 1
  fi
}

layout_flutter_goldens() {
  # golden_toolkit writes "<locale>.<screen>.<device>.png" next to Framefile.json.
  # The script that normally renames them imports package:path and only resolves
  # when it sits inside the app package. On GitHub it is cloned outside the app,
  # so the layout happens here. Missing status-bar overlays are skipped, same as
  # the GitLab Frameit step. iPhone and iPad sizes are normalized to the frames
  # Frameit ships; Android sizes are normalized to the fork's Galaxy S21+ and
  # Pixel Slate frames.
  local src base lang rest screen device dest lower status
  shopt -s nullglob
  mkdir -p test/goldens/fastlane/screenshots
  for src in test/goldens/*.png; do
    base="$(basename "${src}" .png)"
    case "${base}" in
      *framed*) continue ;;
    esac
    lang="${base%%.*}"
    rest="${base#*.}"
    screen="${rest%%.*}"
    device="${rest#*.}"
    if [ -z "${screen}" ] || [ "${screen}" = "${rest}" ] || [ -z "${device}" ]; then
      echo "Skipping unexpected golden name: ${base}"
      continue
    fi
    dest="test/goldens/fastlane/screenshots/${lang}/${device}-${screen}.png"
    mkdir -p "$(dirname "${dest}")"
    lower="$(printf '%s' "${device}" | tr '[:upper:]' '[:lower:]')"
    status="test/static_files/status_bar_${device}.png"
    if [ ! -f "${status}" ]; then
      status="$(find test/static_files -maxdepth 1 -iname "status_bar_${device}.png" 2>/dev/null | head -n 1 || true)"
    fi
    if [ -n "${status}" ] && [ -f "${status}" ]; then
      magick composite -gravity North "${status}" "${src}" "${dest}"
    else
      cp "${src}" "${dest}"
    fi
    if printf '%s' "${lower}" | grep -Eq 'ipad'; then
      magick "${dest}" -resize '2048x2732^' -gravity center -extent 2048x2732 "${dest}"
    elif printf '%s' "${lower}" | grep -Eq 'iphone'; then
      magick "${dest}" -resize '1290x2796^' -gravity center -extent 1290x2796 "${dest}"
    elif printf '%s' "${lower}" | grep -Eq 'pixel_slate|nexus_10'; then
      magick "${dest}" -resize '2304x3313^' -gravity center -extent 2304x3313 "${dest}"
    elif printf '%s' "${lower}" | grep -Eq 'samsung|pixel_|nexus_'; then
      magick "${dest}" -resize '1180x2500^' -gravity center -extent 1180x2500 "${dest}"
    fi
    echo "Prepared $(basename "${dest}") for ${lang}"
  done
}

ensure_bundle() {
  ensure_pipeline_lib
  export GEM_HOME="${ROOT}/.gem"
  export PATH="${GEM_HOME}/bin:${PATH}"
  # Fastlane rejects Bundler 3 and 4. GitHub macOS images ship Bundler 4.
  mkdir -p "${GEM_HOME}/bin"
  gem install bundler:2.7.2 --no-document --bindir "${GEM_HOME}/bin"
  hash -r || true
  export BUNDLE_GEMFILE="${PIPELINE_LIB_DIR}/frontend-template/static/test-goldens/Gemfile"
  export BUNDLE_PATH="${ROOT}/.bundle-frameit"
  export BUNDLE_USER_HOME="${BUNDLE_PATH}"
  export BUNDLE_USER_CACHE="${BUNDLE_PATH}/cache"
  mkdir -p "${BUNDLE_USER_CACHE}"
  bundle _2.7.2_ config set --local path "${BUNDLE_PATH}"
  bundle _2.7.2_ install
}

capture() {
  if [ -f package.json ] && grep -q '"screenshots"' package.json; then
    if [ "$phase" = capture ]; then
      test -d node_modules || { echo 'Run the Android build phase before capture.' >&2; exit 1; }
    elif [ -f package-lock.json ]; then
      npm ci
    else
      npm install
    fi
    if [ "$phase" = all ]; then
      npx playwright install --with-deps chromium || npx playwright install chromium
    fi
    rm -rf test/goldens/fastlane/screenshots
    mkdir -p test/goldens/fastlane/screenshots
    if [ -n "${SCREENSHOT_PLATFORM:-}" ] && [ "$phase" != build ]; then
      maestro_dir="${RUNNER_TEMP:-/tmp}/mainpath-maestro-2.13.0"
      mkdir -p "${maestro_dir}"
      curl --fail --location --silent --show-error https://github.com/mobile-dev-inc/Maestro/releases/download/cli-2.13.0/maestro.zip -o "${maestro_dir}/maestro.zip"
      python3 - "${maestro_dir}" <<'MAESTRO'
import hashlib, pathlib, sys, zipfile
root = pathlib.Path(sys.argv[1])
archive = root / 'maestro.zip'
if hashlib.sha256(archive.read_bytes()).hexdigest() != 'ccc536679ed35e3a84b7e9e5c364f2371204c291fb331fec8c00e3e496dda5ff':
    raise SystemExit('Maestro archive checksum mismatch')
with zipfile.ZipFile(archive) as bundle:
    bundle.extractall(root)
for executable in (root / 'maestro' / 'bin').iterdir():
    executable.chmod(0o755)
MAESTRO
      export MAESTRO_BIN="${maestro_dir}/maestro/bin/maestro"
    fi
    npm run screenshots
    return 0
  fi
  if [ -f pubspec.yaml ]; then
    ensure_pipeline_lib
    ensure_imagemagick
    rsync -a "${PIPELINE_LIB_DIR}/frontend-template/static/" "${ROOT}/"
    flutter pub get
    dart_defines=()
    for env_file in \
      env/shared.custom.env \
      env/shared.generated.env \
      env/screenshot-tests.custom.env \
      env/screenshot-tests.generated.env
    do
      if [ -f "${env_file}" ]; then
        dart_defines+=(--dart-define-from-file="${env_file}")
      fi
    done
    flutter test --update-goldens "${dart_defines[@]}"
    layout_flutter_goldens
    return 0
  fi
  if [ -f ios/fastlane/Snapfile ]; then
    ensure_bundle
    (
      cd ios
      bundle _2.7.2_ exec fastlane snapshot
    )
    python3 "${PIPELINE_LIB_DIR}/frontend-template/general/bin/normalize-native-ios-screenshots.py" \
      --project-dir "${ROOT}"
    return 0
  fi
  if [ -f gradlew ]; then
    chmod +x gradlew
    ./gradlew assembleDebug
    echo "Android debug build finished. Screenshot capture still needs a project screenshots script."
    return 0
  fi
  echo "No screenshot capture entry point found."
  exit 1
}

capture

# The APK is compiled without QEMU or Metro competing for runner resources.
# The emulator action invokes the capture phase in the same checkout afterward.
if [ "$phase" = build ]; then
  exit 0
fi

if [ ! -f test/goldens/Framefile.json ]; then
  echo "Captured files are present, but test/goldens/Framefile.json is missing, so nothing was framed."
  exit 1
fi

ensure_imagemagick
ensure_bundle

cd test/goldens
shopt -s nullglob
mkdir -p fastlane/screenshots
cp Framefile.json fastlane/screenshots/Framefile.json
for asset in ./*.png; do
  cp "${asset}" fastlane/screenshots/
done
if [ -d fonts ]; then
  rm -rf fastlane/screenshots/fonts
  cp -R fonts fastlane/screenshots/fonts
fi

frame_locale() {
  local locale="$1"
  local shot_dir="fastlane/screenshots/${locale}"
  if [ ! -d "${shot_dir}" ]; then
    echo "No PNGs for ${locale}"
    return 0
  fi
  if [ ! -f "${locale}/title.strings" ]; then
    echo "Missing title.strings for ${locale}"
    exit 1
  fi
  cp "${locale}/title.strings" "${shot_dir}/title.strings"
  if [ -f "${locale}/keyword.strings" ]; then
    cp "${locale}/keyword.strings" "${shot_dir}/keyword.strings"
  fi
  local held
  held="$(mktemp -d)"
  for platform in android ios; do
    rm -rf "${held}"
    mkdir -p "${held}"
    local device_re pending
    if [ "${platform}" = "android" ]; then
      device_re='samsung_galaxy|google_pixel|nexus_|pixel_'
    else
      device_re='iphone|ipad'
    fi
    local png base lower
    for png in "${shot_dir}"/*.png; do
      base="$(basename "${png}")"
      lower="$(printf '%s' "${base}" | tr '[:upper:]' '[:lower:]')"
      if ! printf '%s' "${lower}" | grep -Eq "${device_re}"; then
        mv "${png}" "${held}/${base}"
      fi
    done
    pending="$(find "${shot_dir}" -maxdepth 1 -type f -name '*.png' ! -iname '*framed*' | wc -l | tr -d ' ')"
    if [ "${pending}" -eq 0 ]; then
      echo "No unframed ${platform} screenshots for ${locale}"
    else
      echo "Framing ${pending} ${platform} screenshot(s) for ${locale}"
      if [ "${platform}" = "android" ]; then
        sed -i.bak 's/"use_platform": "[^"]*"/"use_platform": "ANDROID"/' fastlane/screenshots/Framefile.json
        sed -i.bak 's/"device_frame_version": "[^"]*"/"device_frame_version": "100"/' fastlane/screenshots/Framefile.json
        rm -f fastlane/screenshots/Framefile.json.bak
        bundle _2.7.2_ exec ruby "${PIPELINE_LIB_DIR}/frontend-template/general/bin/seed-android-frameit-frames.rb"
        (
          cd fastlane/screenshots
          bundle _2.7.2_ exec fastlane frameit android --resume
        )
      else
        sed -i.bak 's/"use_platform": "[^"]*"/"use_platform": "IOS"/' fastlane/screenshots/Framefile.json
        rm -f fastlane/screenshots/Framefile.json.bak
        (
          cd fastlane/screenshots
          bundle _2.7.2_ exec fastlane frameit ios --resume
        )
      fi
    fi
    for png in "${held}"/*.png; do
      mv "${png}" "${shot_dir}/$(basename "${png}")"
    done
  done
  rm -rf "${held}"
}

for locale_dir in */; do
  locale="${locale_dir%/}"
  case "${locale}" in
    fastlane|fonts|static_files) continue ;;
  esac
  frame_locale "${locale}"
done

framed="$(find fastlane/screenshots -type f -iname '*framed*.png' | wc -l | tr -d ' ')"
echo "Framed PNGs: ${framed}"
if [ "${framed}" -eq 0 ]; then
  echo "Frameit produced no framed screenshots."
  exit 1
fi
