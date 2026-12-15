/* Regression probe for XCurl's WinHTTP options in the CrossOver 26.3 runtime.
 * Build: x86_64-w64-mingw32-gcc -Wall -Wextra -Werror -o winhttp-options.exe winhttp-options.c -lwinhttp
 * Run with a disposable WINEPREFIX. No requests are sent.
 */
#define UNICODE
#define _UNICODE
#include <windows.h>
#include <winhttp.h>
#include <stdio.h>

#ifndef WINHTTP_OPTION_IPV6_FAST_FALLBACK
#define WINHTTP_OPTION_IPV6_FAST_FALLBACK 140
#endif

static BOOL check_option(const char *label, HINTERNET handle, DWORD option,
                         void *value, DWORD size, DWORD expected_error)
{
    BOOL result = WinHttpSetOption(handle, option, value, size);
    DWORD error = result ? ERROR_SUCCESS : GetLastError();
    if (error == expected_error && !!result == (expected_error == ERROR_SUCCESS)) return TRUE;
    printf("%s: expected error %lu, got success=%d error=%lu\n", label, expected_error, result, error);
    return FALSE;
}

int main(void)
{
    HINTERNET session, connection = NULL, request = NULL;
    DWORD compression = WINHTTP_DECOMPRESSION_FLAG_ALL, bad_flags = ~0u;
    BOOL fallback = TRUE, passed = TRUE;

    session = WinHttpOpen(L"iOdus WinHTTP probe", WINHTTP_ACCESS_TYPE_NO_PROXY, NULL, NULL, 0);
    if (session) connection = WinHttpConnect(session, L"localhost", INTERNET_DEFAULT_HTTP_PORT, 0);
    if (connection) request = WinHttpOpenRequest(connection, L"GET", L"/", NULL, NULL, NULL, 0);
    if (!request)
    {
        printf("Could not create local WinHTTP handles: %lu\n", GetLastError());
        passed = FALSE;
        goto cleanup;
    }

    passed &= check_option("session fallback", session, WINHTTP_OPTION_IPV6_FAST_FALLBACK,
                           &fallback, sizeof(fallback), ERROR_SUCCESS);
    passed &= check_option("session fallback missing buffer", session, WINHTTP_OPTION_IPV6_FAST_FALLBACK,
                           NULL, 0, ERROR_INSUFFICIENT_BUFFER);
    passed &= check_option("request decompression", request, WINHTTP_OPTION_DECOMPRESSION,
                           &compression, sizeof(compression), ERROR_SUCCESS);
    passed &= check_option("session decompression", session, WINHTTP_OPTION_DECOMPRESSION,
                           &compression, sizeof(compression), ERROR_SUCCESS);
    passed &= check_option("request decompression missing buffer", request, WINHTTP_OPTION_DECOMPRESSION,
                           NULL, 0, ERROR_INSUFFICIENT_BUFFER);
    passed &= check_option("request decompression invalid flags", request, WINHTTP_OPTION_DECOMPRESSION,
                           &bad_flags, sizeof(bad_flags), ERROR_INVALID_PARAMETER);
    passed &= check_option("request decompression invalid buffer", request, WINHTTP_OPTION_DECOMPRESSION,
                           NULL, sizeof(compression), ERROR_INVALID_PARAMETER);
    passed &= check_option("connection decompression", connection, WINHTTP_OPTION_DECOMPRESSION,
                           &compression, sizeof(compression), ERROR_WINHTTP_INCORRECT_HANDLE_TYPE);

cleanup:
    if (request) WinHttpCloseHandle(request);
    if (connection) WinHttpCloseHandle(connection);
    if (session) WinHttpCloseHandle(session);
    if (passed) puts("WinHTTP XCurl option checks passed.");
    return passed ? 0 : 1;
}
