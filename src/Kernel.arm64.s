// ============================================================================
//  Illuminate\Foundation — Application entry point, HTTP Kernel, Console Kernel
//
//    ingot [serve]      start the HTTP server (port from APP_PORT)
//    ingot <command>    any registered command (the commands registry:
//                       route:list — Routing, view:render — View, tinker,
//                       migrate* — Console, db:sql — Sqlite, …)
//
//  _foundation_kernel_main is the entry: on macOS, libSystem calls _main in
//  framework/Platform/Darwin.arm64.s (which first moves onto a thread
//  region, see thread.inc); on Linux, _start in
//  framework/Platform/Linux.arm64.s does.
// ============================================================================
.include "ingot.inc"
.include "core/mem.inc"


SECTION_DATA
.p2align 3
.globl _foundation_requests_served, _foundation_boot_time
_foundation_requests_served: .quad 0
_foundation_boot_time:       .quad 0
_listen_port:     .quad 8000
_one:             .long 1
                  .long 0

// ---------------------------------------------------------------------------
// int _foundation_kernel_main(argc, argv)    x19 argc, then the exit status   x20 argv
FN _foundation_kernel_main
    ENTER
    mov x19, x0
    mov x20, x1
    bl _dotenv_env_load
    bl _core_mem_boot                    // MEMORY_LIMIT & co. (Support/Chunks)
    mov x0, #HOOK_BOOT              // the modules' boot hooks, then the app's
    mov x1, #0                      // service providers (SERVICE_PROVIDER)
    bl _core_hooks_run
    mov x0, #0
    bl _time
    STG x0, _foundation_boot_time, x9
    mov x0, x19
    mov x1, x20
    cmp x19, #2
    b.lt 1f
    bl _console_command             // the commands registry (Console/Console.arm64.s)
    tbz x0, #63, Lexit
    b 2f
1:  bl _foundation_cmd_serve                   // no command: serve
    b Lexit
2:  LSTR x0, "\n  Ingot Framework (arm64)\n\n  Usage: anvil [serve|route:list|view:render <view>]\n         anvil tinker --execute=<expr> | db:sql <file|-> | db:dump <file>\n         anvil migrate[:fresh|:rollback|:status] | db:seed\n\n"
    bl _core_print_cstr
    mov x0, #1
Lexit:
    mov x19, x0
    bl _core_mem_debug_line              // MEMORY_DEBUG: the memory counters
    mov x0, x19
    LEAVE

// ---------------------------------------------------------------------------
// int _foundation_cmd_serve(argc, argv) — `anvil serve` (Foundation/registry.s)
//   x22 port, x23 listening socket, x25 the bind address, [sp] sockaddr_in
// ---------------------------------------------------------------------------
FN _foundation_cmd_serve
    ENTER
    sub sp, sp, #32
    bl _foundation_threads_config              // MIN/TARGET/MAX_THREADS (Foundation/Threads)
    // port
    LSTR x0, "APP_PORT"
    bl _dotenv_env
    mov x22, #8000
    cbz x0, 2f
    bl _core_parse_uint
    cbz x1, 2f
    cbz x0, 2f
    mov x22, x0
2:  STG x22, _listen_port, x9
    // bind address: 127.0.0.1 unless APP_HOST=0.0.0.0
    mov w25, #0x007f
    movk w25, #0x0100, lsl #16      // 127.0.0.1 in network byte order
    LSTR x0, "APP_HOST"
    bl _dotenv_env
    cbz x0, 3f
    LSTR x2, "0.0.0.0"
    bl _core_slice_eq_cstr
    cbz x0, 3f
    mov w25, #0
3:  mov x0, #13                     // SIGPIPE
    mov x1, #1                      // SIG_IGN
    bl _signal
    mov x0, #2                      // AF_INET
    mov x1, #1                      // SOCK_STREAM
    mov x2, #0
    bl _socket
    sxtw x23, w0
    tbnz x23, #63, Lfail
    mov x0, x23
    mov x1, #SOL_SOCKET
    mov x2, #SO_REUSEADDR
    LA x3, _one
    mov x4, #4
    bl _setsockopt
    // struct sockaddr_in on the stack
    stp xzr, xzr, [sp]
    mov w9, #SOCKADDR_FAMILY_HALF
    strh w9, [sp]                   // [sin_len,] sin_family = AF_INET
    rev16 w9, w22
    strh w9, [sp, #2]               // sin_port (big endian)
    str w25, [sp, #4]               // sin_addr
    mov x0, x23
    mov x1, sp
    mov x2, #16
    bl _bind
    cmp w0, #0
    b.ne Lfail
    mov x0, x23
    mov x1, #128
    bl _listen
    cmp w0, #0
    b.ne Lfail
    // banner
    LSTR x0, "\n  \033[37;44m INFO \033[0m Server running on [\033[1mhttp://"
    bl _core_print_cstr
    cbz w25, 4f
    LSTR x0, "127.0.0.1:"
    b 5f
4:  LSTR x0, "0.0.0.0:"
5:  bl _core_print_cstr
    mov x0, x22
    bl _core_print_uint
    LSTR x0, "\033[0m].\n\n  \033[90mIngot — native "
    bl _core_print_cstr
    LA x0, _platform_arch
    bl _core_print_cstr
    LSTR x0, " "
    bl _core_print_cstr
    LA x0, _platform_format
    bl _core_print_cstr
    LSTR x0, " for "
    bl _core_print_cstr
    LA x0, _platform_os
    bl _core_print_cstr
    LSTR x0, ", no PHP was harmed.\n  Press Ctrl+C to stop the server\033[0m\n\n"
    bl _core_print_cstr

    bl _foundation_threads_banner
    mov x0, x23
    bl _foundation_threads_serve               // the pool (Foundation/Threads) until SIGINT/SIGTERM
    b 9f

Lfail:
    LSTR x0, "\n  \033[37;41m ERROR \033[0m Failed to listen on port "
    bl _core_print_cstr
    LDG x0, _listen_port
    bl _core_print_uint
    LSTR x0, " (is it already in use?)\n\n"
    bl _core_print_cstr
    mov x0, #1
9:  add sp, sp, #32
    LEAVE

// ---------------------------------------------------------------------------
//  Illuminate\Foundation\Http\Kernel::handle()
// ---------------------------------------------------------------------------
//  A fatal memory error (PHP's "Allowed memory size of N bytes exhausted")
//  unwinds to the _core_mem_catch here: it is logged on stderr and the request
//  gets the 500 page, as Laravel's HandleExceptions::handleShutdown renders
//  a FatalError (APP_DEBUG off).
FN _foundation_http_handle
    ENTER
    sub sp, sp, #MEMJMP_SIZE
    mov x19, x0
    mov x0, #8                      // CLOCK_UPTIME_RAW
    bl _clock_gettime_nsec_np
    mov x20, x0
    bl _core_arena_reset
    bl _http_response_reset
    mov x0, #HOOK_REQUEST_START     // each module's per-request state (registry:
    mov x1, #REQ_HTTP               // the view, the session, the route)
    bl _core_hooks_run
    TSTG xzr, T_req_method_len, x9
    TSTG xzr, T_req_path_len, x9
    TSTG xzr, T_req_is_head, x9
    mov x0, sp
    bl _core_mem_catch
    cbnz x0, 7f
    mov x0, x19
    bl _http_request_read
    cmp x0, #0
    b.le 8f
    bl _http_request_parse
    cbnz x0, 1f
    mov x0, #400
    bl _http_abort
    b 2f
1:  mov x0, #HOOK_REQUEST_READY     // View::share() (View, Session/Bridge/View)
    mov x1, #0
    bl _core_hooks_run
    bl _foundation_kernel_dispatch
    mov x0, #HOOK_REQUEST_HANDLED   // the session's Set-Cookie, when the browser needs the id
    mov x1, #0
    bl _core_hooks_run
2:  bl _core_mem_uncatch
    mov x0, #HOOK_REQUEST_END       // the modules' request end (registry; the database:
    mov x1, #0                      // PDO's destructor rolls an open transaction back)
    bl _core_hooks_run
    mov x0, x19
    bl _http_response_send
    LA x0, _foundation_requests_served         // shared by every worker
    mov x1, #1
    bl _core_atomic_add
    mov x0, x20
    bl _foundation_log_request
    bl _core_mem_debug_line
9:  add sp, sp, #MEMJMP_SIZE
    LEAVE
8:  bl _core_mem_uncatch
    b 9b
    // out of memory: log it, then the 500 page on a fresh arena
7:  bl _core_mem_fatal_log
    bl _core_arena_reset
    bl _http_response_reset
    mov x0, #HOOK_REQUEST_START     // REQ_RECOVER: what the error page needs
    mov x1, #REQ_RECOVER
    bl _core_hooks_run
    mov x0, sp
    bl _core_mem_catch
    cbnz x0, 6f
    mov x0, #500
    bl _http_abort
    b 2b
6:  bl _http_response_clear              // the error page itself ran out
    mov x0, #500
    bl _http_response_status
    LSTR x0, "500 | Internal Server Error"
    bl _http_echo_cstr
    b 2b

// Send the request through the global middleware (MW_GLOBAL: the app's
// MIDDLEWARE), then the router (the HOOK_DISPATCH slot: Routing, which runs
// the matched route's MW_WEB middleware — session, CSRF — before the
// controller). Unrouted: a file under public/, or 404 / 405.
FN _foundation_kernel_dispatch
    ENTER
    mov x0, #MW_GLOBAL
    bl _http_middleware_run              // Http/Middleware
    cbnz x0, 9f                     // middleware short-circuited
    mov x0, #HOOK_DISPATCH
    bl _core_hook_find
    mov x1, #0
    cbz x0, 3f                      // no router: nothing is routed
    blr x0
    cbnz x0, 9f
3:  mov x20, x1                     // method mismatch?
    LSTR x0, "GET"
    bl _http_request_method_is
    TLDG x9, T_req_is_head
    orr x0, x0, x9
    cbz x0, 4f
    bl _foundation_serve_static
    cbnz x0, 9f
4:  mov x0, #404
    cbz x20, 5f
    mov x0, #405
5:  bl _http_abort
9:  LEAVE

// bool _foundation_serve_static() — files under public/
FN _foundation_serve_static
    ENTER
    TLDG x19, T_req_path
    TLDG x20, T_req_path_len
    cmp x20, #2
    b.lo 8f
    mov x0, x19
    mov x1, x20
    LSTR x2, ".."
    bl _core_mem_find_cstr
    tbz x0, #63, 8f
    add x0, x20, #8
    bl _core_arena_alloc
    cbz x0, 8f
    mov x21, x0
    LSTR x1, "public"
    bl _core_buf_cstr
    mov x1, x19
    mov x2, x20
    bl _core_mem_copy
    strb wzr, [x0]
    mov x0, x21
    bl _core_file_read
    cbz x0, 8f
    bl _http_echo
    // MIME type by extension
    LA x21, l_mime_table
1:  ldp x2, x22, [x21], #16
    cbz x2, 2f
    mov x0, x19
    mov x1, x20
    bl _core_slice_ends_cstr
    cbz x0, 1b
    mov x0, x22
    b 3f
2:  LSTR x0, "application/octet-stream"
3:  bl _http_response_type
    mov x0, #1
    LEAVE
8:  mov x0, #0
    LEAVE

// ---------------------------------------------------------------------------
//  Request log line, `php artisan serve` style
// ---------------------------------------------------------------------------
FN _foundation_log_request
    ENTER
    sub sp, sp, #96
    mov x21, x0
    mov x0, #8
    bl _clock_gettime_nsec_np
    sub x21, x0, x21                // elapsed ns
    mov x0, sp
    bl _time
    mov x0, sp
    add x1, sp, #16
    bl _localtime_r
    TLA x19, T_log_buf
    mov x0, x19
    LSTR x1, "  \033[90m"
    bl _core_buf_cstr
    ldr w1, [sp, #36]               // tm_year
    add x1, x1, #1900
    bl _core_buf_uint
    mov w9, #45
    strb w9, [x0], #1
    ldr w1, [sp, #32]               // tm_mon
    add x1, x1, #1
    bl _core_buf_uint2
    mov w9, #45
    strb w9, [x0], #1
    ldr w1, [sp, #28]               // tm_mday
    bl _core_buf_uint2
    mov w9, #32
    strb w9, [x0], #1
    ldr w1, [sp, #24]               // tm_hour
    bl _core_buf_uint2
    mov w9, #58
    strb w9, [x0], #1
    ldr w1, [sp, #20]               // tm_min
    bl _core_buf_uint2
    mov w9, #58
    strb w9, [x0], #1
    ldr w1, [sp, #16]               // tm_sec
    bl _core_buf_uint2
    LSTR x1, "\033[0m "
    bl _core_buf_cstr
    TLDG x1, T_req_method
    TLDG x2, T_req_method_len
    cmp x2, #10
    b.hi 1f
    mov x22, x2
    bl _core_mem_copy
    b 2f
1:  mov x22, #0
2:  mov w9, #32
    strb w9, [x0], #1
    TLDG x1, T_req_path
    TLDG x2, T_req_path_len
    mov x9, #120
    cmp x2, x9
    csel x2, x2, x9, lo
    add x22, x22, x2
    bl _core_mem_copy
    LSTR x1, " \033[90m"
    bl _core_buf_cstr
    mov x9, #64
    sub x22, x9, x22
    mov w9, #46
3:  cmp x22, #1
    b.lt 4f
    strb w9, [x0], #1
    sub x22, x22, #1
    b 3b
4:  TLDG x23, T_res_status
    LSTR x1, "\033[0m \033[32m"
    cmp x23, #300
    b.lo 5f
    LSTR x1, "\033[0m \033[36m"
    cmp x23, #400
    b.lo 5f
    LSTR x1, "\033[0m \033[33m"
    cmp x23, #500
    b.lo 5f
    LSTR x1, "\033[0m \033[31m"
5:  bl _core_buf_cstr
    mov x1, x23
    bl _core_buf_uint
    LSTR x1, "\033[0m \033[90m~ "
    bl _core_buf_cstr
    mov x9, #1000
    udiv x21, x21, x9               // µs
    udiv x1, x21, x9                // ms
    msub x22, x1, x9, x21           // µs remainder
    bl _core_buf_uint
    mov w9, #46
    strb w9, [x0], #1
    mov x9, #10
    udiv x1, x22, x9
    bl _core_buf_uint2
    LSTR x1, "ms\033[0m\n"
    bl _core_buf_cstr
    sub x20, x0, x19
    LA x0, _core_log_mutex               // one line at a time across threads
    bl _core_mutex_lock
    mov x0, x19
    mov x1, x20
    bl _core_print
    LA x0, _core_log_mutex
    bl _core_mutex_unlock
    add sp, sp, #96
    LEAVE

SECTION_CSTRING
m_css:  .asciz ".css"
m_js:   .asciz ".js"
m_svg:  .asciz ".svg"
m_png:  .asciz ".png"
m_ico:  .asciz ".ico"
m_txt:  .asciz ".txt"
m_html: .asciz ".html"
m_json: .asciz ".json"
t_css:  .asciz "text/css; charset=UTF-8"
t_js:   .asciz "text/javascript; charset=UTF-8"
t_svg:  .asciz "image/svg+xml"
t_png:  .asciz "image/png"
t_ico:  .asciz "image/x-icon"
t_txt:  .asciz "text/plain; charset=UTF-8"
t_html: .asciz "text/html; charset=UTF-8"
t_json: .asciz "application/json"

SECTION_CONST
.p2align 3
l_mime_table:
    .quad m_css, t_css, m_js, t_js, m_svg, t_svg, m_png, t_png
    .quad m_ico, t_ico, m_txt, t_txt, m_html, t_html, m_json, t_json
    .quad 0, 0
