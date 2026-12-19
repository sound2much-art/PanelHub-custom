# Run with zsh (macOS).
# Custom build: gets the newest Panel Hub Custom and installs it, in one command:
#   zsh ~/Documents/"PANEL AI"/update.sh
# 1. Opens the repo's ZIP in your browser (the repo is private: the browser is signed in to GitHub, Terminal isn't).
# 2. Waits for it in ~/Downloads (a ZIP, or a folder if Safari unpacked it).
# 3. Replaces ~/Documents/PANEL AI/PanelHub-custom-main with it, then runs build.sh install.
# Touches only: ~/Downloads/PanelHub-custom-main(.zip), ~/Documents/PANEL AI/PanelHub-custom-main and this script.

main() {
  local work="$HOME/Documents/PANEL AI"
  local dl="$HOME/Downloads"
  local name="PanelHub-custom-main"
  local url="https://github.com/sound2much-art/PanelHub-custom/archive/refs/heads/main.zip"

  cd "$work" || { echo "Missing folder: $work"; return 1; }
  # Old downloads under the exact same name, so the new one gets that name (no "(1)" or " 2").
  /bin/rm -rf "$dl/$name" "$dl/$name.zip" "$work/$name.zip"

  echo "Downloading in your browser..."
  open "$url" || return 1

  local got="" waited=0
  while (( waited < 180 )); do
    # Complete ZIP (Chrome/Firefox, or Safari before it unpacks it): take it at once.
    if [[ -f "$dl/$name.zip" ]] && unzip -tq "$dl/$name.zip" >/dev/null 2>&1 \
        && /bin/mv -f "$dl/$name.zip" "$work/$name.zip" 2>/dev/null; then
      got=zip; break
    fi
    # Safari unpacked it and moved the ZIP to the Trash.
    if [[ -d "$dl/$name/tools" && ! -e "$dl/$name.zip" ]]; then
      sleep 2; got=dir; break
    fi
    sleep 1; waited=$((waited + 1))
  done
  if [[ -z "$got" ]]; then
    echo "No download after 3 minutes. Sign in to GitHub in your browser, then run this again."
    return 1
  fi

  /bin/rm -rf "$work/$name"
  if [[ $got == zip ]]; then
    ditto -x -k "$work/$name.zip" "$work" && /bin/rm -f "$work/$name.zip" || return 1
  else
    /bin/mv "$dl/$name" "$work/$name" || return 1
  fi
  [[ -f "$work/$name/build.sh" ]] || { echo "The download has no build.sh."; return 1; }
  echo "Unpacked in $work/$name"

  # Keep this script current (rename, so the running copy is not overwritten).
  if [[ -f "$work/$name/update.sh" ]]; then
    /bin/cp "$work/$name/update.sh" "$work/.update.sh.new" && /bin/mv -f "$work/.update.sh.new" "$work/update.sh"
  fi

  cd "$work/$name" && zsh ./build.sh install
}

main "$@"; exit $?
