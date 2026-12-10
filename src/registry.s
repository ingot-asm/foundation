// ============================================================================
//  The kernel's registrations (include/registry.inc; Kernel.<arch>.s).
//  bin/ingot-<os>-<arch> with no command serves too.
// ============================================================================
.include "ingot.inc"

COMMAND "serve", _foundation_cmd_serve
