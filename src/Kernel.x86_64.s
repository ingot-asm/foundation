# ============================================================================
#  Illuminate\Foundation — Application entry point, HTTP Kernel, Console Kernel
#  (x86-64 port of Kernel.arm64.s)
#
#    ingot [serve]      start the HTTP server (port from APP_PORT)
#    ingot <command>    any registered command (the commands registry:
#                       route:list — Routing, view:render — View, tinker,
#                       migrate* — Console, db:sql — Sqlite, …)
#
#  _start in framework/Platform/Linux.x86_64.s (after it set up the main
#  thread's context, see thread.inc) calls _foundation_kernel_main(argc, argv).
# ============================================================================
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

# ---------------------------------------------------------------------------
# int _foundation_kernel_main(argc, argv)
#   rbx argc, then the exit status       r12 argv
# ---------------------------------------------------------------------------
FN _foundation_kernel_main
    ENTER
    mov rbx, rdi
    mov r12, rsi
    call _dotenv_env_load
    call _core_mem_boot                          # MEMORY_LIMIT & co. (Support/Chunks)
    mov edi, HOOK_BOOT                      # the modules' boot hooks, then the app's
    xor esi, esi                            # service providers (SERVICE_PROVIDER)
    call _core_hooks_run
    xor edi, edi
    call _time
    STG rax, _foundation_boot_time
    mov rdi, rbx
    mov rsi, r12
    cmp rbx, 2
    jl 1f
    call _console_command                   # the commands registry (Console/Console.x86_64.s)
    test rax, rax
    jns Lexit
    jmp 2f
1:  call _foundation_cmd_serve                         # no command: serve
    jmp Lexit
2:  LSTR rdi, "\n  Ingot Framework (x86_64)\n\n  Usage: anvil [serve|route:list|view:render <view>]\n         anvil tinker --execute=<expr> | db:sql <file|-> | db:dump <file>\n         anvil migrate[:fresh|:rollback|:status] | db:seed\n\n"
    call _core_print_cstr
    mov eax, 1
Lexit:
    mov rbx, rax
    call _core_mem_debug_line                    # MEMORY_DEBUG: the memory counters
    mov rax, rbx
    LEAVE

# ---------------------------------------------------------------------------
# int _foundation_cmd_serve(argc, argv) — `anvil serve` (Foundation/registry.s)
#   rbx the bind address   r14 port   r15 listening socket
#   [rsp .. rsp+16) struct sockaddr_in
# ---------------------------------------------------------------------------
FN _foundation_cmd_serve
    ENTER 16
    call _foundation_threads_config                    # MIN/TARGET/MAX_THREADS (Foundation/Threads)
    # port
    LSTR rdi, "APP_PORT"
    call _dotenv_env
    mov r14d, 8000
    test rax, rax
    jz 2f
    mov rdi, rax
    mov rsi, rdx
    call _core_parse_uint
    test rdx, rdx
    jz 2f
    test rax, rax
    jz 2f
    mov r14, rax
2:  STG r14, _listen_port
    # bind address: 127.0.0.1 unless APP_HOST=0.0.0.0
    mov ebx, 0x0100007f                     # 127.0.0.1 in network byte order
    LSTR rdi, "APP_HOST"
    call _dotenv_env
    test rax, rax
    jz 3f
    mov rdi, rax
    mov rsi, rdx
    LSTR rdx, "0.0.0.0"
    call _core_slice_eq_cstr
    test rax, rax
    jz 3f
    xor ebx, ebx
3:  mov edi, 13                             # SIGPIPE
    mov esi, 1                              # SIG_IGN
    call _signal
    mov edi, 2                              # AF_INET
    mov esi, 1                              # SOCK_STREAM
    xor edx, edx
    call _socket
    movsxd r15, eax
    test r15, r15
    js Lfail
    mov rdi, r15
    mov esi, SOL_SOCKET
    mov edx, SO_REUSEADDR
    LA rcx, _one
    mov r8d, 4
    call _setsockopt
    # struct sockaddr_in on the stack
    mov qword ptr [rsp], 0
    mov qword ptr [rsp + 8], 0
    mov word ptr [rsp], SOCKADDR_FAMILY_HALF    # sin_family = AF_INET
    mov eax, r14d
    xchg al, ah
    mov word ptr [rsp + 2], ax              # sin_port (big endian)
    mov dword ptr [rsp + 4], ebx            # sin_addr
    mov rdi, r15
    mov rsi, rsp
    mov edx, 16
    call _bind
    test eax, eax
    jnz Lfail
    mov rdi, r15
    mov esi, 128
    call _listen
    test eax, eax
    jnz Lfail
    # banner
    LSTR rdi, "\n  \033[37;44m INFO \033[0m Server running on [\033[1mhttp://"
    call _core_print_cstr
    test ebx, ebx
    jz 4f
    LSTR rdi, "127.0.0.1:"
    jmp 5f
4:  LSTR rdi, "0.0.0.0:"
5:  call _core_print_cstr
    mov rdi, r14
    call _core_print_uint
    LSTR rdi, "\033[0m].\n\n  \033[90mIngot — native "
    call _core_print_cstr
    LA rdi, _platform_arch
    call _core_print_cstr
    LSTR rdi, " "
    call _core_print_cstr
    LA rdi, _platform_format
    call _core_print_cstr
    LSTR rdi, " for "
    call _core_print_cstr
    LA rdi, _platform_os
    call _core_print_cstr
    LSTR rdi, ", no PHP was harmed.\n  Press Ctrl+C to stop the server\033[0m\n\n"
    call _core_print_cstr

    call _foundation_threads_banner
    mov rdi, r15
    call _foundation_threads_serve                     # the pool (Foundation/Threads) until SIGINT/SIGTERM
    LEAVE

Lfail:
    LSTR rdi, "\n  \033[37;41m ERROR \033[0m Failed to listen on port "
    call _core_print_cstr
    LDG rdi, _listen_port
    call _core_print_uint
    LSTR rdi, " (is it already in use?)\n\n"
    call _core_print_cstr
    mov eax, 1
    LEAVE

# ---------------------------------------------------------------------------
#  Illuminate\Foundation\Http\Kernel::handle()
#  A fatal memory error (PHP's "Allowed memory size of N bytes exhausted")
#  unwinds to the _core_mem_catch here: it is logged on stderr and the request
#  gets the 500 page, as Laravel's HandleExceptions::handleShutdown renders
#  a FatalError (APP_DEBUG off).
#    rbx client fd, r12 start time (ns), [rsp] the MEMJMP buffer
# ---------------------------------------------------------------------------
FN _foundation_http_handle
    ENTER MEMJMP_SIZE
    mov rbx, rdi
    mov edi, 8                              # clock id (ignored on Linux)
    call _clock_gettime_nsec_np
    mov r12, rax
    call _core_arena_reset
    call _http_response_reset
    mov edi, HOOK_REQUEST_START             # each module's per-request state (registry:
    mov esi, REQ_HTTP                       # the view, the session, the route)
    call _core_hooks_run
    mov qword ptr fs:[T_req_method_len], 0
    mov qword ptr fs:[T_req_path_len], 0
    mov qword ptr fs:[T_req_is_head], 0
    mov rdi, rsp
    call _core_mem_catch
    test rax, rax
    jnz 7f
    mov rdi, rbx
    call _http_request_read
    test rax, rax
    jle 8f
    call _http_request_parse
    test rax, rax
    jnz 1f
    mov edi, 400
    call _http_abort
    jmp 2f
1:  mov edi, HOOK_REQUEST_READY             # View::share() (View, Session/Bridge/View)
    xor esi, esi
    call _core_hooks_run
    call _foundation_kernel_dispatch
    mov edi, HOOK_REQUEST_HANDLED           # the session's Set-Cookie, when the browser needs the id
    xor esi, esi
    call _core_hooks_run
2:  call _core_mem_uncatch
    mov edi, HOOK_REQUEST_END               # the modules' request end (registry; the database:
    xor esi, esi                            # PDO's destructor rolls an open transaction back)
    call _core_hooks_run
    mov rdi, rbx
    call _http_response_send
    lock inc qword ptr [rip + _foundation_requests_served]   # shared by every worker
    mov rdi, r12
    call _foundation_log_request
    call _core_mem_debug_line
9:  LEAVE
8:  call _core_mem_uncatch
    jmp 9b
    # out of memory: log it, then the 500 page on a fresh arena
7:  call _core_mem_fatal_log
    call _core_arena_reset
    call _http_response_reset
    mov edi, HOOK_REQUEST_START             # REQ_RECOVER: what the error page needs
    mov esi, REQ_RECOVER
    call _core_hooks_run
    mov rdi, rsp
    call _core_mem_catch
    test rax, rax
    jnz 6f
    mov edi, 500
    call _http_abort
    jmp 2b
6:  call _http_response_clear                    # the error page itself ran out
    mov edi, 500
    call _http_response_status
    LSTR rdi, "500 | Internal Server Error"
    call _http_echo_cstr
    jmp 2b

# Send the request through the global middleware (MW_GLOBAL: the app's
# MIDDLEWARE), then the router (the HOOK_DISPATCH slot: Routing, which runs
# the matched route's MW_WEB middleware — session, CSRF — before the
# controller). Unrouted: a file under public/, or 404 / 405.
#   r12 "URI matched with another method"
FN _foundation_kernel_dispatch
    ENTER
    mov edi, MW_GLOBAL
    call _http_middleware_run                    # Http/Middleware
    test rax, rax
    jnz 9f                                  # middleware short-circuited
    mov edi, HOOK_DISPATCH
    call _core_hook_find
    xor edx, edx
    test rax, rax
    jz 3f                                   # no router: nothing is routed
    call rax
    test rax, rax
    jnz 9f
3:  mov r12, rdx                            # method mismatch?
    LSTR rdi, "GET"
    call _http_request_method_is
    or rax, qword ptr fs:[T_req_is_head]
    jz 4f
    call _foundation_serve_static
    test rax, rax
    jnz 9f
4:  mov edi, 404
    test r12, r12
    jz 5f
    mov edi, 405
5:  call _http_abort
9:  LEAVE

# bool _foundation_serve_static() — files under public/
#   rbx path, r12 path len, r13 path buffer / mime cursor, r14 mime type
FN _foundation_serve_static
    ENTER
    TLDG rbx, T_req_path
    TLDG r12, T_req_path_len
    cmp r12, 2
    jb 8f
    mov rdi, rbx
    mov rsi, r12
    LSTR rdx, ".."
    call _core_mem_find_cstr
    test rax, rax
    jns 8f
    lea rdi, [r12 + 8]
    call _core_arena_alloc
    test rax, rax
    jz 8f
    mov r13, rax
    mov rdi, rax
    LSTR rsi, "public"
    call _core_buf_cstr
    mov rdi, rax
    mov rsi, rbx
    mov rdx, r12
    call _core_mem_copy
    mov byte ptr [rax], 0
    mov rdi, r13
    call _core_file_read
    test rax, rax
    jz 8f
    mov rdi, rax
    mov rsi, rdx
    call _http_echo
    # MIME type by extension
    LA r13, l_mime_table
1:  mov rdx, qword ptr [r13]
    mov r14, qword ptr [r13 + 8]
    add r13, 16
    test rdx, rdx
    jz 2f
    mov rdi, rbx
    mov rsi, r12
    call _core_slice_ends_cstr
    test rax, rax
    jz 1b
    mov rdi, r14
    jmp 3f
2:  LSTR rdi, "application/octet-stream"
3:  call _http_response_type
    mov eax, 1
    LEAVE
8:  xor eax, eax
    LEAVE

# ---------------------------------------------------------------------------
#  Request log line, `php artisan serve` style
#    rbx _log_buf, r12 elapsed ns, r13 cursor, r14 column count / µs rest,
#    r15 status; [rsp] time_t, [rsp+16] struct tm
# ---------------------------------------------------------------------------
FN _foundation_log_request
    ENTER 80
    mov r12, rdi
    mov edi, 8
    call _clock_gettime_nsec_np
    sub rax, r12
    mov r12, rax                            # elapsed ns
    mov rdi, rsp
    call _time
    mov rdi, rsp
    lea rsi, [rsp + 16]
    call _localtime_r
    TLA rbx, T_log_buf
    mov rdi, rbx
    LSTR rsi, "  \033[90m"
    call _core_buf_cstr
    mov esi, dword ptr [rsp + 36]           # tm_year
    add rsi, 1900
    mov rdi, rax
    call _core_buf_uint
    mov byte ptr [rax], 45
    lea rdi, [rax + 1]
    mov esi, dword ptr [rsp + 32]           # tm_mon
    inc rsi
    call _core_buf_uint2
    mov byte ptr [rax], 45
    lea rdi, [rax + 1]
    mov esi, dword ptr [rsp + 28]           # tm_mday
    call _core_buf_uint2
    mov byte ptr [rax], 32
    lea rdi, [rax + 1]
    mov esi, dword ptr [rsp + 24]           # tm_hour
    call _core_buf_uint2
    mov byte ptr [rax], 58
    lea rdi, [rax + 1]
    mov esi, dword ptr [rsp + 20]           # tm_min
    call _core_buf_uint2
    mov byte ptr [rax], 58
    lea rdi, [rax + 1]
    mov esi, dword ptr [rsp + 16]           # tm_sec
    call _core_buf_uint2
    mov rdi, rax
    LSTR rsi, "\033[0m "
    call _core_buf_cstr
    TLDG rsi, T_req_method
    TLDG rdx, T_req_method_len
    cmp rdx, 10
    ja 1f
    mov r14, rdx
    mov rdi, rax
    call _core_mem_copy
    jmp 2f
1:  xor r14d, r14d
2:  mov byte ptr [rax], 32
    lea rdi, [rax + 1]
    TLDG rsi, T_req_path
    TLDG rdx, T_req_path_len
    mov ecx, 120
    cmp rdx, rcx
    cmovae rdx, rcx
    add r14, rdx
    call _core_mem_copy
    mov rdi, rax
    LSTR rsi, " \033[90m"
    call _core_buf_cstr
    mov ecx, 64
    sub rcx, r14
3:  cmp rcx, 1
    jl 4f
    mov byte ptr [rax], 46
    inc rax
    dec rcx
    jmp 3b
4:  TLDG r15, T_res_status
    LSTR rsi, "\033[0m \033[32m"
    cmp r15, 300
    jb 5f
    LSTR rsi, "\033[0m \033[36m"
    cmp r15, 400
    jb 5f
    LSTR rsi, "\033[0m \033[33m"
    cmp r15, 500
    jb 5f
    LSTR rsi, "\033[0m \033[31m"
5:  mov rdi, rax
    call _core_buf_cstr
    mov rdi, rax
    mov rsi, r15
    call _core_buf_uint
    mov rdi, rax
    LSTR rsi, "\033[0m \033[90m~ "
    call _core_buf_cstr
    mov r13, rax
    mov rax, r12
    xor edx, edx
    mov ecx, 1000
    div rcx                                 # µs
    xor edx, edx
    div rcx                                 # ms, rdx = µs remainder
    mov r14, rdx
    mov rdi, r13
    mov rsi, rax
    call _core_buf_uint
    mov byte ptr [rax], 46
    lea r13, [rax + 1]
    mov rax, r14
    xor edx, edx
    mov ecx, 10
    div rcx
    mov rdi, r13
    mov rsi, rax
    call _core_buf_uint2
    mov rdi, rax
    LSTR rsi, "ms\033[0m\n"
    call _core_buf_cstr
    sub rax, rbx
    mov r12, rax
    LA rdi, _core_log_mutex                      # one line at a time across threads
    call _core_mutex_lock
    mov rdi, rbx
    mov rsi, r12
    call _core_print
    LA rdi, _core_log_mutex
    call _core_mutex_unlock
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
