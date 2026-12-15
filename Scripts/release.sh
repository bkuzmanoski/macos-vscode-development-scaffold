#!/bin/zsh

set -u

if ! zmodload zsh/system; then
  print -u2 "Could not load required module: zsh/system"
  exit 1
fi

# ======================================================================================================================
# Configuration
# ======================================================================================================================

# Paths
readonly SCRIPT_DIR="${0:A:h}"
readonly PROJECT_DIR="${SCRIPT_DIR}/.."
readonly RELEASES_DIR="${PROJECT_DIR}/Releases"
readonly ASSETS_DIR="${RELEASES_DIR}/Assets"
readonly TEMPORARYITEMS_DIR="${RELEASES_DIR}/TemporaryItems"
readonly LOCK_FILE_PATH="${RELEASES_DIR}/release.lock"
readonly BUMP_VERSION_SCRIPT_PATH="${SCRIPT_DIR}/bump_version.sh"
readonly COMMAND_OUTPUT_PATH="${TEMPORARYITEMS_DIR}/command_output.log"

# 1Password Secrets References (Interactive Sessions Only)
readonly OP_APPLE_ID_REF="op://path/to/secret"            # TODO: Update
readonly OP_NOTARYTOOL_PASSWORD_REF="op://path/to/secret" # TODO: Update
readonly OP_SENTRY_AUTH_TOKEN_REF="op://path/to/secret"   # TODO: Update

# Project Settings
readonly DEVELOPMENT_TEAM=""                                     # TODO: Update
readonly SIGNING_IDENTITY=""                                     # TODO: Update
readonly XCODE_PROJECT_PATH="${PROJECT_DIR}/<AppName>.xcodeproj" # TODO: Update
readonly VERSION_XCCONFIG_PATH="${PROJECT_DIR}/Config/Version.xcconfig"
readonly BUILD_SCHEME="" # TODO: Update
readonly -A RELEASE_CONFIGURATIONS=( # TODO: Update
  # [plugin]=build_configuration[|release_repository_dir|release_repository_name]
)
readonly PRODUCTION_RELEASE_CONFIGURATION_KEY="" # TODO: Update

# Sentry Settings
readonly SENTRY_ORG=""     # TODO: Update
readonly SENTRY_PROJECT="" # TODO: Update

# GitHub Settings
readonly RELEASE_REPOSITORY_OWNER="" # TODO: Update

# DMG Settings
readonly DMG_FILENAME="<AppName>.dmg"                          # TODO: Update
readonly DMG_BACKGROUND_PATH="${ASSETS_DIR}/DMGBackground.png" # TODO: Update
readonly DMG_WINDOW_POS_X=200                                  # TODO: Update
readonly DMG_WINDOW_POS_Y=120                                  # TODO: Update
readonly DMG_WINDOW_WIDTH=640                                  # TODO: Update
readonly DMG_WINDOW_HEIGHT=540                                 # TODO: Update
readonly DMG_ICON_SIZE=100                                     # TODO: Update
readonly DMG_APP_ICON_POS_X=167                                # TODO: Update
readonly DMG_APP_ICON_POS_Y=274                                # TODO: Update
readonly DMG_APP_DROP_LINK_POS_X=473                           # TODO: Update
readonly DMG_APP_DROP_LINK_POS_Y=274                           # TODO: Update

# Dependencies
readonly -a REQUIRED_COMMANDS=("${BUMP_VERSION_SCRIPT_PATH}" "xcodebuild" "jq" "xcrun" "create-dmg" "sentry" "gh")
readonly -a REQUIRED_XCODE_TOOLS=("notarytool" "stapler")
readonly -a REQUIRED_PATHS=("${XCODE_PROJECT_PATH}" "${VERSION_XCCONFIG_PATH}" "${DMG_BACKGROUND_PATH}")
readonly -a REQUIRED_SECRETS=("${OP_APPLE_ID_REF}" "${OP_NOTARYTOOL_PASSWORD_REF}" "${OP_SENTRY_AUTH_TOKEN_REF}")
readonly -a REQUIRED_BUILD_SETTINGS=("PRODUCT_NAME" "MACOSX_DEPLOYMENT_TARGET" "MARKETING_VERSION" "CURRENT_PROJECT_VERSION")

# ======================================================================================================================
# Utility Functions
# ======================================================================================================================

readonly OUTPUT_PADDING="           "

function log_stage() {
  print -P "\n$(date +%H:%M:%S) %B‣ $*%b"
}

function log_info() {
  print "${OUTPUT_PADDING}– $*"
}

function log_success() {
  print -P "${OUTPUT_PADDING}%F{green}✓ $*%f"
}

function log_warning() {
  print -P "${OUTPUT_PADDING}%F{yellow}! $*%f"
}

function log_error() {
  print -P "${OUTPUT_PADDING}%F{red}✗ $*%f"
}

function log_failure_and_exit() {
  print -P "\n%F{red}%BRelease failed%b%f\n$*"
  exit 1
}

function clear_lines() {
  local -r number_of_lines=${1:-1}

  for ((i = 1; i <= number_of_lines; i++)); do
    print -nP '\e[1A\e[2K\r'
  done
}

function run_command() {
  local -r command_description=$1
  shift

  log_info "${command_description}"
  print "[$(date +%H:%M:%S)] $*" >>"${COMMAND_OUTPUT_PATH}"

  local output
  local exit_code

  output=$("$@" 2>&1)
  exit_code=$?

  print "${output}\n" >>"${COMMAND_OUTPUT_PATH}"

  if [[ ${exit_code} -ne 0 ]]; then
    clear_lines 1
    log_error "${command_description}"
    log_failure_and_exit "Last command failed (${exit_code}).\nDetails: ${COMMAND_OUTPUT_PATH}"
  fi
}

typeset -g lock_fd=""

function acquire_lock() {
  if ! mkdir -p "${RELEASES_DIR}" &>/dev/null; then
    log_failure_and_exit "Could not create releases directory: ${RELEASES_DIR}"
  fi

  if ! zsystem supports flock &>/dev/null; then
    log_failure_and_exit "Could not acquire release lock (flock is not supported)."
  fi

  if ! touch "${LOCK_FILE_PATH}" 2>/dev/null; then
    log_failure_and_exit "Could not create release lock file: ${LOCK_FILE_PATH}"
  fi

  if ! zsystem flock -t 0 -f lock_fd "${LOCK_FILE_PATH}" 2>/dev/null; then
    log_failure_and_exit "Another process is holding a lock."
  fi
}

function release_lock() {
  if [[ -n "${lock_fd}" ]]; then
    zsystem flock -u "${lock_fd}" 2>/dev/null
    lock_fd=""
  fi
}

# ======================================================================================================================
# Release Script
# ======================================================================================================================

acquire_lock

trap 'release_lock' EXIT
trap 'release_lock; exit 130' INT
trap 'release_lock; exit 143' TERM

log_stage "Select release configuration"

typeset -a release_configuration_keys=("${(@ko)RELEASE_CONFIGURATIONS}")
typeset release_configuration_key="${RELEASE_CONFIGURATION:-}"

if [[ -n "${release_configuration_key}" ]]; then
  if [[ -z "${RELEASE_CONFIGURATIONS[$release_configuration_key]:-}" ]]; then
    log_failure_and_exit "Invalid release configuration: ${release_configuration_key}"
  fi

  log_success "${release_configuration_key}"
else
  if [[ ! -t 0 ]]; then
    log_failure_and_exit "Missing environment variable: RELEASE_CONFIGURATION"
  fi

  for ((i = 1; i <= ${#release_configuration_keys[@]}; i++)); do
    print "${OUTPUT_PADDING}${i}) ${release_configuration_keys[$i]}"
  done

  print

  while true; do
    read -r "choice?${OUTPUT_PADDING}Enter choice (1-${#release_configuration_keys[@]}): "

    if [[ "${choice:-}" =~ ^[1-9][0-9]*$ ]] && ((choice >= 1 && choice <= ${#release_configuration_keys[@]})); then
      release_configuration_key="${release_configuration_keys[${choice}]}"

      clear_lines "$((${#release_configuration_keys[@]} + 2))"
      log_success "${release_configuration_key}"

      break
    else
      clear_lines 1
    fi
  done
fi

typeset -a release_configuration_parts=("${(s:|:)RELEASE_CONFIGURATIONS[$release_configuration_key]}")
typeset build_configuration="${release_configuration_parts[1]}"
typeset local_release=0
typeset release_repository_dir
typeset release_repository_name

if ((${#release_configuration_parts[@]} < 3)); then
  local_release=1
  log_warning "No release repository configured for '${release_configuration_key}' releases. Release artefacts will not be uploaded to GitHub."
else
  release_repository_dir="${release_configuration_parts[2]}"
  release_repository_name="${release_configuration_parts[3]}"

  if [[ ! -d "${release_repository_dir}" ]]; then
    log_failure_and_exit "Release repository directory does not exist: ${release_repository_dir}"
  fi
fi

# ----------------------------------------------------------------------------------------------------------------------

log_stage "Select release type"

typeset -a release_type_options=("Major" "Minor" "Patch" "Keep current version")
typeset release_type="${RELEASE_TYPE:-}"

if [[ -n "${release_type}" ]]; then
  typeset found_release_type=0

  for release_type_option in "${release_type_options[@]}"; do
    if [[ "${release_type:l}" == "${release_type_option:l}" ]]; then
      release_type="${release_type_option}"
      found_release_type=1

      break
    fi
  done

  if ((! found_release_type)); then
    log_failure_and_exit "Invalid release type: ${release_type}"
  fi

  log_success "${release_type}"
else
  if [[ ! -t 0 ]]; then
    log_failure_and_exit "Missing environment variable: RELEASE_TYPE"
  fi

  for ((i = 1; i <= ${#release_type_options[@]}; i++)); do
    print "${OUTPUT_PADDING}${i}) ${release_type_options[$i]}"
  done

  print

  while true; do
    read -r "choice?${OUTPUT_PADDING}Enter choice (1-${#release_type_options[@]}): "

    if [[ "${choice:-}" =~ ^[1-9][0-9]*$ ]] && ((choice >= 1 && choice <= ${#release_type_options[@]})); then
      release_type="${release_type_options[${choice}]}"

      clear_lines "$((${#release_type_options[@]} + 2))"
      log_success "${release_type}"

      break
    else
      clear_lines 1
    fi
  done
fi

# ----------------------------------------------------------------------------------------------------------------------

log_stage "Checking dependencies"

typeset missing_dependencies=0

for command in "${REQUIRED_COMMANDS[@]}"; do
  if ! command -v "${command}" &>/dev/null; then
    log_error "${command}"
    missing_dependencies=$((missing_dependencies + 1))
  else
    log_success "${command}"
  fi
done

if [[ ${missing_dependencies} -gt 0 ]]; then
  log_failure_and_exit "One or more dependencies are missing."
fi

for xcode_tool in "${REQUIRED_XCODE_TOOLS[@]}"; do
  if ! xcrun --find "${xcode_tool}" &>/dev/null; then
    log_error "${xcode_tool}"
    missing_dependencies=$((missing_dependencies + 1))
  else
    log_success "${xcode_tool}"
  fi
done

if [[ ${missing_dependencies} -gt 0 ]]; then
  log_failure_and_exit "One or more dependencies are missing."
fi

for required_path in "${REQUIRED_PATHS[@]}"; do
  if [[ ! -e "${required_path}" ]]; then
    log_error "${required_path}"
    missing_dependencies=$((missing_dependencies + 1))
  else
    log_success "${required_path}"
  fi
done

if [[ ${missing_dependencies} -gt 0 ]]; then
  log_failure_and_exit "One or more dependencies are missing."
fi

# ----------------------------------------------------------------------------------------------------------------------

typeset apple_id="${APPLE_ID:-}"
typeset notarytool_password="${NOTARYTOOL_PASSWORD:-}"
typeset sentry_auth_token="${SENTRY_AUTH_TOKEN:-}"

if [[ -n "${apple_id}" && -n "${notarytool_password}" && -n "${sentry_auth_token}" ]]; then
  log_stage "Using secrets from environment variables"

  log_success "APPLE_ID"
  log_success "NOTARYTOOL_PASSWORD"
  log_success "SENTRY_AUTH_TOKEN"
else
  log_stage "Retrieving secrets from 1Password"

  if ! command -v op &>/dev/null; then
    log_failure_and_exit "1Password CLI not available."
  fi

  typeset -A secrets
  typeset -a missing_secrets=()
  typeset secret_value

  for secret_ref in "${REQUIRED_SECRETS[@]}"; do
    if ! secret_value=$(op read --no-newline "${secret_ref}" 2>/dev/null); then
      log_error "${secret_ref}"
      missing_secrets+=("${secret_ref}")
    else
      log_success "${secret_ref}"
      secrets[$secret_ref]=${secret_value}
    fi
  done

  if [[ ${#missing_secrets[@]} -gt 0 ]]; then
    log_failure_and_exit "One or more required secrets could not be retrieved."
  fi

  apple_id=${secrets[${OP_APPLE_ID_REF}]}
  notarytool_password=${secrets[${OP_NOTARYTOOL_PASSWORD_REF}]}
  sentry_auth_token=${secrets[${OP_SENTRY_AUTH_TOKEN_REF}]}
fi

# ----------------------------------------------------------------------------------------------------------------------

if [[ "${release_type}" != "Keep current version" ]]; then
  log_stage "Setting app version"

  if grep -qE '"(MARKETING_VERSION|CURRENT_PROJECT_VERSION)(\[[^]]*\])?"[[:space:]]*:' "${XCODE_PROJECT_PATH}/project.xcproj"; then
    log_failure_and_exit "MARKETING_VERSION or CURRENT_PROJECT_VERSION is set in the project file and overrides ${VERSION_XCCONFIG_PATH:t}.\nRemove it from the project and target build settings."
  fi

  typeset bump_version_output

  if ! bump_version_output=$("${BUMP_VERSION_SCRIPT_PATH}" "--${release_type:l}" "${VERSION_XCCONFIG_PATH}" 2>&1); then
    log_error "${release_type} version bump"
    log_failure_and_exit "${bump_version_output}"
  fi
fi

# ----------------------------------------------------------------------------------------------------------------------

log_stage "Reading build settings from Xcode"

typeset -A build_settings=(
  ${(f)"$(
    xcodebuild \
      -project "${XCODE_PROJECT_PATH}" \
      -scheme "${BUILD_SCHEME}" \
      -configuration "${build_configuration}" \
      -showBuildSettings \
      -json \
      2>/dev/null \
      | jq \
        '.[0].buildSettings as $settings | $ARGS.positional[] | select(($settings[.] // "") != "") | ., $settings[.]' \
        --args "${REQUIRED_BUILD_SETTINGS[@]}" \
        --raw-output \
        2>/dev/null
  )"}
)
typeset -a missing_settings=()

for setting in "${REQUIRED_BUILD_SETTINGS[@]}"; do
  if [[ -z "${build_settings[$setting]:-}" ]]; then
    log_error "${setting}"
    missing_settings+=("${setting}")
  else
    log_success "${setting}: ${build_settings[$setting]}"
  fi
done

if [[ ${#missing_settings[@]} -gt 0 ]]; then
  log_failure_and_exit "One or more required build settings are missing."
fi

readonly product_name=${build_settings[PRODUCT_NAME]}
readonly version=${build_settings[MARKETING_VERSION]}
readonly build_number=${build_settings[CURRENT_PROJECT_VERSION]}
readonly version_and_build_number="${version} (${build_number})"

# ----------------------------------------------------------------------------------------------------------------------

log_stage "Starting release process"

log_info "Development team: ${DEVELOPMENT_TEAM}"
log_info "Signing identity: ${SIGNING_IDENTITY}"
log_info "Xcode project: ${XCODE_PROJECT_PATH}"
log_info "Build scheme: ${BUILD_SCHEME}"
log_info "Build configuration: ${build_configuration}"
log_info "Sentry organization: ${SENTRY_ORG}"
log_info "Sentry project: ${SENTRY_PROJECT}"

mkdir -p "${TEMPORARYITEMS_DIR}"

# ----------------------------------------------------------------------------------------------------------------------

log_stage "Creating app bundle"

readonly staging_dir="${TEMPORARYITEMS_DIR}/Staging"
readonly export_options_plist_path="${TEMPORARYITEMS_DIR}/ExportOptions.plist"
readonly archive_path="${TEMPORARYITEMS_DIR}/${product_name} ${version_and_build_number}.xcarchive"
readonly bundle_path="${staging_dir}/${product_name}.app"

run_command "Archiving application" xcodebuild archive \
  -project "${XCODE_PROJECT_PATH}" \
  -scheme "${BUILD_SCHEME}" \
  -configuration "${build_configuration}" \
  -archivePath "${archive_path}"

log_info "Creating \"ExportOptions.plist\""
command cat >"${export_options_plist_path}" <<-EOF
	<?xml version="1.0" encoding="UTF-8"?>
	<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
	<plist version="1.0">
	<dict>
	<key>method</key>
	<string>developer-id</string>
	<key>signingStyle</key>
	<string>automatic</string>
	</dict>
	</plist>
EOF

mkdir -p "${staging_dir}"

run_command "Exporting app bundle" xcodebuild \
  -exportArchive \
  -archivePath "${archive_path}" \
  -exportPath "${staging_dir}" \
  -exportOptionsPlist "${export_options_plist_path}"

# ----------------------------------------------------------------------------------------------------------------------

log_stage "Notarizing app bundle"

readonly unnotarized_bundle_zip_path="${TEMPORARYITEMS_DIR}/${product_name} ${version_and_build_number} Unnotarized.zip"

run_command "Zipping app bundle for notarization" ditto -c -k --sequesterRsrc --keepParent "${bundle_path}" "${unnotarized_bundle_zip_path}"

run_command "Submitting zip file to notary service" xcrun notarytool submit \
  --wait \
  --team-id "${DEVELOPMENT_TEAM}" \
  --apple-id "${apple_id}" \
  --password "${notarytool_password}" \
  "${unnotarized_bundle_zip_path}"

run_command "Stapling notarization ticket to app bundle" xcrun stapler staple "${bundle_path}"

rm -f "${unnotarized_bundle_zip_path}" &>/dev/null

# ----------------------------------------------------------------------------------------------------------------------

log_stage "Creating release artefacts"

readonly notarized_bundle_zip_path="${TEMPORARYITEMS_DIR}/${product_name} ${version_and_build_number}.zip"

if [[ "${release_configuration_key}" == "${PRODUCTION_RELEASE_CONFIGURATION_KEY}" ]]; then
  readonly dmg_path="${TEMPORARYITEMS_DIR}/${DMG_FILENAME}"

  run_command "Creating DMG" create-dmg \
    --volname "${product_name}" \
    --background "${DMG_BACKGROUND_PATH}" \
    --window-pos "${DMG_WINDOW_POS_X}" "${DMG_WINDOW_POS_Y}" \
    --window-size "${DMG_WINDOW_WIDTH}" "${DMG_WINDOW_HEIGHT}" \
    --icon-size "${DMG_ICON_SIZE}" \
    --icon "${bundle_path:t}" "${DMG_APP_ICON_POS_X}" "${DMG_APP_ICON_POS_Y}" \
    --hide-extension "${bundle_path:t}" \
    --app-drop-link "${DMG_APP_DROP_LINK_POS_X}" "${DMG_APP_DROP_LINK_POS_Y}" \
    "${dmg_path}" \
    "${staging_dir}"

  run_command "Signing DMG with Developer ID" codesign --sign "${SIGNING_IDENTITY}" "${dmg_path}"
  run_command "Zipping app archive" ditto -c -k --sequesterRsrc --keepParent "${archive_path}" "${RELEASES_DIR}/${archive_path:t}.zip"
fi

run_command "Zipping notarized app bundle" ditto -c -k --sequesterRsrc --keepParent "${bundle_path}" "${notarized_bundle_zip_path}"

# ----------------------------------------------------------------------------------------------------------------------

log_stage "Uploading debug symbols to Sentry"

SENTRY_AUTH_TOKEN="${sentry_auth_token}" SENTRY_FORCE_ENV_TOKEN=1 run_command "Uploading dSYMs" sentry debug-files upload \
  --include-sources \
  --org "${SENTRY_ORG}" \
  --project "${SENTRY_PROJECT}" \
  "${archive_path}/dSYMs"

# ----------------------------------------------------------------------------------------------------------------------

typeset release_artefacts_dir="${RELEASES_DIR}/To upload"
typeset release_artefacts_uploaded=0
typeset github_release_is_draft=0

if ((local_release)); then
  mkdir -p "${release_artefacts_dir}"
  cp "${notarized_bundle_zip_path}" "${release_artefacts_dir}/${notarized_bundle_zip_path:t}"
else
  log_stage "Creating GitHub release"

  typeset current_dir="${PWD}"

  cd "${release_repository_dir}"

  if git rev-parse -q --verify "refs/tags/v${version}" &>/dev/null; then
    log_warning "Tag 'v${version}' already exists, skipping creation"
  else
    run_command "Creating tag" git tag -a "v${version}" -m "Release version ${version_and_build_number}"
    run_command "Pushing tag to remote repository" git push origin "v${version}"
  fi

  if gh release view "v${version}" &>/dev/null; then
    log_warning "Release for tag 'v${version}' already exists, skipping creation"

    mkdir -p "${release_artefacts_dir}"
    cp "${notarized_bundle_zip_path}" "${release_artefacts_dir}/${notarized_bundle_zip_path:t}"

    if [[ "${release_configuration_key}" == "${PRODUCTION_RELEASE_CONFIGURATION_KEY}" ]]; then
      cp "${dmg_path}" "${release_artefacts_dir}/${dmg_path:t}"
    fi
  else
    typeset -a github_release_arguments=()

    if [[ "${release_configuration_key}" == "${PRODUCTION_RELEASE_CONFIGURATION_KEY}" ]]; then
      github_release_is_draft=1
      github_release_arguments+=("--draft" "${dmg_path}")
    fi

    github_release_arguments+=("${notarized_bundle_zip_path}")

    run_command "Creating release and uploading artefacts" gh release create \
      "v${version}" \
      --title "Release ${version}" \
      --latest \
      "${github_release_arguments[@]}"

    release_artefacts_uploaded=1
  fi

  cd "${current_dir}"
fi

# ----------------------------------------------------------------------------------------------------------------------

log_stage "Release process complete"

rm -rf "${TEMPORARYITEMS_DIR}" &>/dev/null

if ((local_release)); then
  log_info "App bundle: ${release_artefacts_dir}/${notarized_bundle_zip_path:t}"
elif ((release_artefacts_uploaded)); then
  if ((github_release_is_draft)); then
    log_info "GitHub release (draft): https://github.com/${RELEASE_REPOSITORY_OWNER}/${release_repository_name}/releases"
  else
    log_info "GitHub release: https://github.com/${RELEASE_REPOSITORY_OWNER}/${release_repository_name}/releases/tag/v${version}"
  fi
else
  log_warning "Release artefacts ready for manual upload in: ${release_artefacts_dir}"
fi
