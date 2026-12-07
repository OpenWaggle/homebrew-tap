#!/bin/bash
# Shared by the tests: reads a script out of Casks/openwaggle.rb.

# Prints the content of the cask's `generated_script "<name>"` heredoc without its indentation,
# as Ruby's squiggly heredoc would. Fails when the cask has no such script.
generated_script()
{
  local cask script
  cask="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/Casks/openwaggle.rb"
  script="$(awk -v start="  generated_script \"$1\", content: <<~'SH'" '
    $0 == start { inside = 1; next }
    inside && /^  SH$/ { exit }
    inside { sub(/^    /, ""); print }' "${cask}")"
  if [[ "${script%%$'\n'*}" != "#!/bin/bash" ]]
  then
    printf 'Could not read the generated script %s from %s\n' "$1" "${cask}" >&2
    return 1
  fi
  printf '%s\n' "${script}"
}
