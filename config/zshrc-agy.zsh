export PATH="$HOME/.local/bin:$PATH"

# Keep Antigravity CLI bottom statusline pinned and remember per-session window size
agy() {
  local agy_bin="$HOME/.local/bin/agy"
  local geom_bin="$HOME/.local/bin/agy-window-geom"
  if grep -q '"preset_mode"[[:space:]]*:[[:space:]]*"default"' "$HOME/.cache/agy-statusline/ui_prefs.json" 2>/dev/null; then
    "$agy_bin" "$@"
    return $?
  fi
  local arg
  for arg in "$@"; do
    case "$arg" in
      -p|--print|--prompt|-h|--help|--settings|--settings=*|acp|agent|agents|changelog|help|install|mcp|mic-serve|models|plugin|plugins|remote-control|update)
        "$agy_bin" "$@"
        return $?
        ;;
    esac
  done
  if [ -x "$geom_bin" ]; then
    "$geom_bin" restore "$PWD" "$@" >/dev/null 2>&1 || true
  fi
  local settings_json='{"altScreenMode":"always","colorScheme":"terminal"}'
  if grep -q '"terminal_theme"[[:space:]]*:[[:space:]]*"Basic"' "$HOME/.cache/agy-statusline/ui_prefs.json" 2>/dev/null; then
    settings_json='{"altScreenMode":"always","colorScheme":"light"}'
  fi
  "$agy_bin" --settings "$settings_json" "$@"
  local rc=$?
  if [ -x "$geom_bin" ]; then
    "$geom_bin" save >/dev/null 2>&1 || true
  fi
  return $rc
}
