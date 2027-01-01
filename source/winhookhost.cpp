#define _WIN32_WINNT 0x0A00
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <cstdio>

static void GetExeDir(wchar_t* out, size_t count)
{
    wchar_t path[MAX_PATH] = {};
    GetModuleFileNameW(nullptr, path, ARRAYSIZE(path));
    wchar_t* slash = wcsrchr(path, L'\\');
    if (slash)
        *slash = 0;
    wcsncpy_s(out, count, path, _TRUNCATE);
}

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int)
{
    HANDLE mutex = CreateMutexW(nullptr, TRUE, L"Local\\Win10WhiteFlashFixHost");
    if (!mutex || GetLastError() == ERROR_ALREADY_EXISTS)
        return 0;

    wchar_t dir[MAX_PATH] = {};
    wchar_t dllPath[MAX_PATH] = {};
    GetExeDir(dir, ARRAYSIZE(dir));
    _snwprintf_s(dllPath, ARRAYSIZE(dllPath), _TRUNCATE,
                 L"%s\\WhiteFlashFixHook_v1.4.dll", dir);

    HMODULE hookDll = LoadLibraryW(dllPath);
    if (!hookDll)
        return 1;

    HOOKPROC cbtProc = (HOOKPROC)GetProcAddress(hookDll, "CBTProc");
    if (!cbtProc)
        return 1;

    HHOOK hook = SetWindowsHookExW(WH_CBT, cbtProc, hookDll, 0);
    if (!hook)
        return 1;

    MSG msg;
    while (GetMessageW(&msg, nullptr, 0, 0) > 0)
    {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }

    UnhookWindowsHookEx(hook);
    return 0;
}
