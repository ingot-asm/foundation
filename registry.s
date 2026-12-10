// ============================================================================
//  The kernel's registrations (include/registry.inc; Kernel.<arch>.s).
//  `ingot` with no command serves too.
// ============================================================================
.include "ingot.inc"

COMMAND "serve", _cmd_serve
