#!/bin/sh
# Builds highlight-and-ask and connects it to Sioyek. Safe to run again.
set -e
cd "$(dirname "$0")"
config="$HOME/.config/sioyek"
dest="$config/ask"
./build.sh
mkdir -p "$dest"
if [ "$(pwd -P)" != "$(cd "$dest" && pwd -P)" ]; then
  # Replace the program in one step, so a window that is open keeps working.
  cp SioyekAsk "$dest/SioyekAsk.new" && mv -f "$dest/SioyekAsk.new" "$dest/SioyekAsk"
  cp ask_core.py window.html AskWindow.m build.sh install.sh test_ask_core.py "$dest/"
fi

add_line() {  # file, text that marks it as present, line to add
  touch "$1"
  if ! grep -q "^[[:space:]]*$2" "$1"; then
    [ -s "$1" ] && [ -n "$(tail -c 1 "$1")" ] && echo >> "$1"
    printf '%s\n' "$3" >> "$1"
  fi
}
# Sioyek splits commands on spaces and takes quotes literally, so no quotes here.
program=$(printf '%s' "$dest/SioyekAsk" | sed 's/ /\\ /g')
add_line "$config/prefs_user.config" "new_command _ask_claude " \
  "new_command _ask_claude $program %{file_path} %{page_number} %{selection_begin_document} %{selected_text}"
add_line "$config/keys_user.config" "_ask_claude " "_ask_claude <C-a>"
echo "Installed in $dest. Restart Sioyek to use it."
