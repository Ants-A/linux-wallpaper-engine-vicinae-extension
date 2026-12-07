#!/usr/bin/env bash
# wpengine-pick.sh — pick a wallpaper (vicinae), apply it, run matugen
# Usage: wpengine-pick.sh            (picker)
#        wpengine-pick.sh --restore  (relaunch last wallpaper, for autostart)

SCALING="fill"
LINKS="$HOME/.cache/wpengine-previews"
STATE="$HOME/.cache/wpengine-last"
MODE_STATE="$HOME/.cache/wpengine-mode"
PERF_STATE="$HOME/.cache/wpengine-performance"
FRAME="$HOME/.cache/wpengine-frame.png"

steam_roots() {
  printf '%s\n' "$HOME/.steam/steam" "$HOME/.steam/root" "$HOME/.local/share/Steam" \
    /usr/local/share/steam /usr/share/steam
}

steam_libraries() {
  local root vdf
  while IFS= read -r root; do
    [ -d "$root/steamapps" ] && printf '%s\n' "$root"
    vdf="$root/steamapps/libraryfolders.vdf"
    [ -r "$vdf" ] && sed -nE 's/^[[:space:]]*"path"[[:space:]]*"([^"]+)".*/\1/p' "$vdf"
  done < <(steam_roots)
}

find_steam_path() {
  local suffix="$1" library
  local -a libraries
  mapfile -t libraries < <(steam_libraries)
  for library in "${libraries[@]}"; do
    [ -d "$library/$suffix" ] && { printf '%s\n' "$library/$suffix"; return 0; }
  done
  return 1
}

WORKSHOP="$(find_steam_path steamapps/workshop/content/431960 || true)"
ASSETS="$(find_steam_path steamapps/common/wallpaper_engine/assets || true)"

detect_monitors() {
  if command -v hyprctl >/dev/null && hyprctl monitors -j >/dev/null 2>&1; then
    hyprctl monitors -j | jq -r '.[].name'
  elif command -v niri >/dev/null && niri msg --json outputs >/dev/null 2>&1; then
    niri msg --json outputs | jq -r 'keys[]'
  elif command -v wlr-randr >/dev/null; then
    wlr-randr | awk '/^[^ ]/ {print $1}'
  fi
}

launch() {   # $1 = wallpaper folder
  local mode="${2:-$(cat "$MODE_STATE" 2>/dev/null)}"
  local performance="${3:-$(cat "$PERF_STATE" 2>/dev/null)}"
  pkill -CONT -x linux-wallpaper 2>/dev/null || true
  pkill -x linux-wallpaper 2>/dev/null
  mapfile -t MONITORS < <(detect_monitors)
  [ ${#MONITORS[@]} -eq 0 ] && { echo "No monitors detected" >&2; return 1; }
  args=(--assets-dir "$ASSETS" --silent --layer background)
  case "$performance" in
    low) args+=(--fps 15) ;;
    high) args+=(--fps 60) ;;
    *) args+=(--fps 30) ;;
  esac
  if [ "$mode" = "extend" ] && [ ${#MONITORS[@]} -gt 1 ]; then
    local joined
    joined=$(IFS=,; echo "${MONITORS[*]}")
    args+=(--scaling "$SCALING" --screen-span "$joined" --bg "$1")
  elif [ ${#MONITORS[@]} -gt 1 ] && [ "$(jq -r '.type // empty' "$1/project.json" 2>/dev/null)" = "scene" ]; then
    # Scene effects need separate graphics state for each output.
    : > "$HOME/.cache/wpengine.log"
    for m in "${MONITORS[@]}"; do
      setsid linux-wallpaperengine "${args[@]}" --scaling "$SCALING" \
        --screen-root "$m" "$1" >>"$HOME/.cache/wpengine.log" 2>&1 &
    done
    return
  else
    args+=(--scaling "$SCALING")
    for m in "${MONITORS[@]}"; do
      args+=(--screen-root "$m")
    done
    args+=("$1")
  fi
  setsid linux-wallpaperengine "${args[@]}" >"$HOME/.cache/wpengine.log" 2>&1 &
}

preview_of() {
  local dir="$1" p=""
  if [ -f "$dir/project.json" ]; then
    p=$(jq -r '.preview // empty' "$dir/project.json" 2>/dev/null)
    [ -n "$p" ] && [ -f "$dir/$p" ] && { echo "$dir/$p"; return; }
  fi
  ls "$dir"/preview.* 2>/dev/null | head -n1
}

render_wallpaper_frame() {   # render a frame and start the wallpaper behind the transition
  local dir="$1" mode="$2" performance="$3" monitor render pid cover_pid cover_image namespace cover_ready=0
  local theme_pid launch_result=0
  # Keep the fullscreen watcher from killing the screenshot process.
  local lock_fd
  exec {lock_fd}>"$HOME/.cache/wpengine-render.lock"
  flock -x "$lock_fd" || return 1
  mapfile -t MONITORS < <(detect_monitors)
  [ ${#MONITORS[@]} -gt 0 ] || { exec {lock_fd}>&-; return 1; }
  monitor="${MONITORS[0]}"
  render="$FRAME.render.png"
  rm -f "$render"
  pkill -x linux-wallpaper 2>/dev/null || true
  # Cover the capture surface with a still image while the engine renders.
  # A separate bottom-layer daemon stays above the background-layer capture.
  namespace="capture-$$"
  cover_image="$FRAME"
  [ -s "$cover_image" ] || cover_image=$(preview_of "$dir")
  awww-daemon --layer bottom --namespace "$namespace" --no-cache \
    >"$HOME/.cache/wpengine-cover.log" 2>&1 &
  cover_pid=$!
  for _ in $(seq 1 40); do
    if awww img --namespace "$namespace" "$cover_image" --transition-type none >/dev/null 2>&1; then
      cover_ready=1
      break
    fi
    kill -0 "$cover_pid" 2>/dev/null || break
    sleep 0.05
  done
  if [ "$cover_ready" -ne 1 ]; then
    kill "$cover_pid" 2>/dev/null || true
    wait "$cover_pid" 2>/dev/null || true
    exec {lock_fd}>&-
    return 1
  fi
  local -a args=(--assets-dir "$ASSETS" --silent --fps 30)
  args+=(--layer background --screenshot "$render" --screenshot-delay 0 \
    --screen-root "$monitor" --scaling "$SCALING" --bg "$dir")
  linux-wallpaperengine "${args[@]}" \
    >"$HOME/.cache/wpengine-render.log" 2>&1 &
  pid=$!
  for _ in $(seq 1 120); do
    if [ -s "$render" ] && identify "$render" >/dev/null 2>&1; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      mv "$render" "$FRAME"
      # Fade the cover itself: it sits above both the capture and the normal
      # wallpaper surface, so a transition on the background would be hidden.
      awww img "$FRAME" --transition-type none
      awww img --namespace "$namespace" "$FRAME" --transition-type fade --transition-duration 1
      # Start the live surface and theme generation while the cover is fading.
      # Neither child should keep the render lock after this function returns.
      ( exec {lock_fd}>&-; matugen image "$FRAME" --source-color-index 0 ) &
      theme_pid=$!
      if [ "$performance" != "potato" ]; then
        ( exec {lock_fd}>&-; launch "$dir" "$mode" "$performance" ) || launch_result=$?
      fi
      sleep 1
      kill "$cover_pid" 2>/dev/null || true
      wait "$cover_pid" 2>/dev/null || true
      exec {lock_fd}>&-
      wait "$theme_pid" || true
      return "$launch_result"
    fi
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.25
  done
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  rm -f "$render"
  kill "$cover_pid" 2>/dev/null || true
  wait "$cover_pid" 2>/dev/null || true
  exec {lock_fd}>&-
  return 1
}

apply() {   # $1 = wallpaper folder
  local dir="$1" mode="${2:-duplicate}" performance="${3:-medium}" real
  real=$(preview_of "$dir")
  echo "$dir" > "$STATE"
  printf '%s\n' "$mode" > "$MODE_STATE"
  printf '%s\n' "$performance" > "$PERF_STATE"
  if [ -n "$real" ]; then
    if render_wallpaper_frame "$dir" "$mode" "$performance"; then
      return 0
    else
      echo "Could not render a native-resolution frame; keeping the current awww image" >&2
    fi
  fi
  [ "$performance" = "potato" ] || launch "$dir" "$mode" "$performance"
}

# --- Restore mode (autostart) ---
if [ "$1" = "--restore" ]; then
  [ -n "$ASSETS" ] && [ -n "$WORKSHOP" ] || { echo "Wallpaper Engine assets or workshop not found" >&2; exit 1; }
  for _ in $(seq 60); do
    [ -d "$ASSETS" ] && [ -d "$WORKSHOP" ] && break
    sleep 1
  done
  dir=$(cat "$STATE" 2>/dev/null)
  [ -d "$dir" ] || { echo "Saved wallpaper folder not found: $dir" >&2; exit 1; }
  performance=$(cat "$PERF_STATE" 2>/dev/null)
  if [ "$performance" = "potato" ]; then
    pkill -x linux-wallpaper 2>/dev/null || true
    [ -s "$FRAME" ] && awww img "$FRAME" --transition-type none
  else
    # Keep a still image above the engine while its new surface initializes.
    cover_image="$FRAME"
    [ -s "$cover_image" ] || cover_image=$(preview_of "$dir")
    cover_pid=""
    if [ -n "$cover_image" ] && [ -s "$cover_image" ]; then
      namespace="restore-$$"
      awww-daemon --layer bottom --namespace "$namespace" --no-cache \
        >"$HOME/.cache/wpengine-cover.log" 2>&1 &
      cover_pid=$!
      for _ in $(seq 1 40); do
        awww img --namespace "$namespace" "$cover_image" --transition-type none >/dev/null 2>&1 && break
        kill -0 "$cover_pid" 2>/dev/null || break
        sleep 0.05
      done
    fi
    launch "$dir" "$(cat "$MODE_STATE" 2>/dev/null)" "$performance"
    result=$?
    if [ -n "$cover_pid" ]; then
      ( sleep 0.1; kill "$cover_pid" 2>/dev/null || true ) >/dev/null 2>&1 &
    fi
    exit "$result"
  fi
  exit $?
fi

# --- Apply mode (used by the vicinae extension) ---
if [ "$1" = "--apply" ]; then
  [ -d "$2" ] || exit 1
  mode="${3:-duplicate}"
  [ "$mode" = "extend" ] || mode="duplicate"
  performance="${4:-$(cat "$PERF_STATE" 2>/dev/null)}"
  case "$performance" in potato|low|high) ;; *) performance="medium" ;; esac
  apply "$2" "$mode" "$performance"
  exit $?
fi

# --- Picker mode (dmenu fallback) ---
[ -n "$WORKSHOP" ] && [ -d "$WORKSHOP" ] || { echo "Steam Workshop folder for Wallpaper Engine not found" >&2; exit 1; }
[ -n "$ASSETS" ] && [ -d "$ASSETS" ] || { echo "Wallpaper Engine assets folder not found" >&2; exit 1; }
mkdir -p "$HOME/.config/quickshell/assets"

list_previews() {
  rm -rf "$LINKS"; mkdir -p "$LINKS"
  for dir in "$WORKSHOP"/*/; do
    dir="${dir%/}"
    id=$(basename "$dir")
    prev=$(preview_of "$dir"); [ -z "$prev" ] && continue
    title=$(jq -r '.title // empty' "$dir/project.json" 2>/dev/null)
    [ -z "$title" ] && title="$id"
    safe=$(printf '%s' "$title" | tr '/\n' '--')
    ext="${prev##*.}"
    link="$LINKS/$safe.$ext"
    [ -e "$link" ] || [ -L "$link" ] && link="$LINKS/$safe ($id).$ext"
    ln -s "$prev" "$link"
    echo "$link"
  done | sort
}

choice=$(list_previews | vicinae dmenu -p "Pick a wallpaper...")
[ -z "$choice" ] && exit 0
[ -e "$choice" ] || exit 0
apply "$(dirname "$(readlink -f "$choice")")"
