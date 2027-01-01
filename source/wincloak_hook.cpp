#define _WIN32_WINNT 0x0A00
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <dwmapi.h>
#include <psapi.h>
#include <uxtheme.h>
#include <cstring>

#pragma comment(lib, "dwmapi.lib")
#pragma comment(lib, "user32.lib")
#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "psapi.lib")
#pragma comment(lib, "gdi32.lib")

// Edge: cloak ordinary new windows for 500 ms before revealing them.
// Explorer: never cloaked; only its background erase colour is changed.
static const DWORD kEdgeCloakMs = 500;

struct SubclassEntry
{
    HWND hwnd;
    WNDPROC oldProc;
    bool cloakedOnce;
};

static SubclassEntry g_entries[512];
static CRITICAL_SECTION g_lock;

using OpenThemeData_t = HTHEME(WINAPI*)(HWND, LPCWSTR);
using OpenThemeDataForDpi_t = HTHEME(WINAPI*)(HWND, LPCWSTR, UINT);
using OpenThemeDataEx_t = HTHEME(WINAPI*)(HWND, LPCWSTR, DWORD);
using AllowDarkModeForWindow_t = bool(WINAPI*)(HWND, bool);
using SetWindowTheme_t = HRESULT(WINAPI*)(HWND, LPCWSTR, LPCWSTR);

static OpenThemeData_t g_openThemeData = nullptr;
static OpenThemeDataForDpi_t g_openThemeDataForDpi = nullptr;
static OpenThemeDataEx_t g_openThemeDataEx = nullptr;
static OpenThemeData_t g_openNcThemeData = nullptr;
static AllowDarkModeForWindow_t g_allowDarkModeForWindow = nullptr;
static SetWindowTheme_t g_setWindowTheme = nullptr;
static bool g_themeHooksInstalled = false;
static HBRUSH g_darkBackgroundBrush = nullptr;

static bool InstallSubclass(HWND hwnd);

static void GetCurrentProcessBaseName(wchar_t* out, size_t count)
{
    wchar_t path[MAX_PATH] = {};
    DWORD len = GetModuleFileNameW(nullptr, path, ARRAYSIZE(path));
    if (!len)
    {
        out[0] = 0;
        return;
    }
    const wchar_t* base = wcsrchr(path, L'\\');
    base = base ? base + 1 : path;
    wcsncpy_s(out, count, base, _TRUNCATE);
}

static bool IsDarkModeActive()
{
    DWORD value = 1;
    DWORD size = sizeof(value);
    LONG rc = RegGetValueW(
        HKEY_CURRENT_USER,
        L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
        L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &value, &size);
    return rc == ERROR_SUCCESS && value == 0;
}

// Explorer's window class background still resolves to a white system brush in
// dark mode. Erase newly exposed client area with the Explorer content colour
// (#202020) instead, so the brief intermediate frame stays dark.
static HBRUSH GetDarkBackgroundBrush()
{
    HBRUSH existing = (HBRUSH)InterlockedCompareExchangePointer(
        (PVOID volatile*)&g_darkBackgroundBrush, nullptr, nullptr);
    if (existing)
        return existing;

    HBRUSH created = CreateSolidBrush(RGB(32, 32, 32));
    if (!created)
        return nullptr;

    PVOID previous = InterlockedCompareExchangePointer(
        (PVOID volatile*)&g_darkBackgroundBrush, created, nullptr);
    if (previous)
    {
        DeleteObject(created);
        return (HBRUSH)previous;
    }
    return created;
}

static bool IsCurrentProcessExplorer()
{
    wchar_t proc[128] = {};
    GetCurrentProcessBaseName(proc, ARRAYSIZE(proc));
    return _wcsicmp(proc, L"explorer.exe") == 0;
}

static void PinSelf()
{
    static LONG pinned = 0;
    if (InterlockedCompareExchange(&pinned, 1, 0) == 0)
    {
        HMODULE self = nullptr;
        GetModuleHandleExW(
            GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN,
            (LPCWSTR)&PinSelf, &self);
    }
}

static bool IsScrollBarClass(LPCWSTR cls)
{
    return cls && _wcsicmp(cls, L"ScrollBar") == 0;
}

static HTHEME WINAPI OpenThemeData_Wrapper(HWND hwnd, LPCWSTR cls)
{
    if (IsDarkModeActive() && IsScrollBarClass(cls) && g_openThemeData)
    {
        if (g_allowDarkModeForWindow && hwnd)
            g_allowDarkModeForWindow(hwnd, true);
        HTHEME theme = g_openThemeData(hwnd, L"DarkMode_Explorer::Scrollbar");
        if (!theme)
            theme = g_openThemeData(nullptr, L"DarkMode_Explorer::Scrollbar");
        if (theme)
            return theme;
    }
    return g_openThemeData ? g_openThemeData(hwnd, cls) : nullptr;
}

static HTHEME WINAPI OpenThemeDataForDpi_Wrapper(HWND hwnd, LPCWSTR cls, UINT dpi)
{
    if (IsDarkModeActive() && IsScrollBarClass(cls) && g_openThemeDataForDpi)
    {
        if (g_allowDarkModeForWindow && hwnd)
            g_allowDarkModeForWindow(hwnd, true);
        HTHEME theme = g_openThemeDataForDpi(hwnd, L"DarkMode_Explorer::Scrollbar", dpi);
        if (!theme)
            theme = g_openThemeDataForDpi(nullptr, L"DarkMode_Explorer::Scrollbar", dpi);
        if (theme)
            return theme;
    }
    return g_openThemeDataForDpi ? g_openThemeDataForDpi(hwnd, cls, dpi) : nullptr;
}

static HTHEME WINAPI OpenThemeDataEx_Wrapper(HWND hwnd, LPCWSTR cls, DWORD flags)
{
    if (IsDarkModeActive() && IsScrollBarClass(cls) && g_openThemeDataEx)
    {
        if (g_allowDarkModeForWindow && hwnd)
            g_allowDarkModeForWindow(hwnd, true);
        HTHEME theme = g_openThemeDataEx(hwnd, L"DarkMode_Explorer::Scrollbar", flags);
        if (!theme)
            theme = g_openThemeDataEx(nullptr, L"DarkMode_Explorer::Scrollbar", flags);
        if (theme)
            return theme;
    }
    return g_openThemeDataEx ? g_openThemeDataEx(hwnd, cls, flags) : nullptr;
}

static HTHEME WINAPI OpenNcThemeData_Wrapper(HWND hwnd, LPCWSTR cls)
{
    if (IsDarkModeActive() && IsScrollBarClass(cls) && g_openNcThemeData)
    {
        if (g_allowDarkModeForWindow && hwnd)
            g_allowDarkModeForWindow(hwnd, true);
        HTHEME theme = g_openNcThemeData(nullptr, L"DarkMode_Explorer::Scrollbar");
        if (theme)
            return theme;
    }
    return g_openNcThemeData ? g_openNcThemeData(hwnd, cls) : nullptr;
}

static void InitThemeFunctions()
{
    if (g_openThemeData)
        return;

    HMODULE ux = GetModuleHandleW(L"uxtheme.dll");
    if (!ux)
        ux = LoadLibraryW(L"uxtheme.dll");
    if (!ux)
        return;

    g_openThemeData = (OpenThemeData_t)GetProcAddress(ux, "OpenThemeData");
    g_openThemeDataForDpi = (OpenThemeDataForDpi_t)GetProcAddress(ux, "OpenThemeDataForDpi");
    g_openThemeDataEx = (OpenThemeDataEx_t)GetProcAddress(ux, "OpenThemeDataEx");
    g_openNcThemeData = (OpenThemeData_t)GetProcAddress(ux, MAKEINTRESOURCEA(49));
    g_allowDarkModeForWindow =
        (AllowDarkModeForWindow_t)GetProcAddress(ux, MAKEINTRESOURCEA(133));
    g_setWindowTheme = (SetWindowTheme_t)GetProcAddress(ux, "SetWindowTheme");
}

static bool ReplaceImportSlot(PVOID* slot, PVOID replacement)
{
    if (!slot || !replacement || *slot == replacement)
        return false;

    DWORD oldProtect = 0;
    if (!VirtualProtect(slot, sizeof(PVOID), PAGE_READWRITE, &oldProtect))
        return false;
    *slot = replacement;
    VirtualProtect(slot, sizeof(PVOID), oldProtect, &oldProtect);
    return true;
}

static void PatchThunkTable(BYTE* moduleBase, IMAGE_THUNK_DATA* names,
                            IMAGE_THUNK_DATA* iat)
{
    if (!names || !iat)
        return;

    for (size_t i = 0; names[i].u1.AddressOfData != 0; ++i)
    {
        PVOID replacement = nullptr;
        if (IMAGE_SNAP_BY_ORDINAL(names[i].u1.Ordinal))
        {
            WORD ordinal = IMAGE_ORDINAL(names[i].u1.Ordinal);
            if (ordinal == 49 && g_openNcThemeData)
                replacement = (PVOID)OpenNcThemeData_Wrapper;
        }
        else
        {
            IMAGE_IMPORT_BY_NAME* ibn =
                (IMAGE_IMPORT_BY_NAME*)(moduleBase + names[i].u1.AddressOfData);
            if (ibn)
            {
                if (std::strcmp(ibn->Name, "OpenThemeData") == 0 && g_openThemeData)
                    replacement = (PVOID)OpenThemeData_Wrapper;
                else if (std::strcmp(ibn->Name, "OpenThemeDataForDpi") == 0 &&
                         g_openThemeDataForDpi)
                    replacement = (PVOID)OpenThemeDataForDpi_Wrapper;
                else if (std::strcmp(ibn->Name, "OpenThemeDataEx") == 0 &&
                         g_openThemeDataEx)
                    replacement = (PVOID)OpenThemeDataEx_Wrapper;
            }
        }

        if (replacement)
            ReplaceImportSlot((PVOID*)&iat[i].u1.Function, replacement);
    }
}

static int PatchModuleImports(HMODULE module)
{
    if (!module)
        return 0;

    BYTE* base = (BYTE*)module;
    IMAGE_DOS_HEADER* dos = (IMAGE_DOS_HEADER*)base;
    if (dos->e_magic != IMAGE_DOS_SIGNATURE)
        return 0;
    IMAGE_NT_HEADERS* nt = (IMAGE_NT_HEADERS*)(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE)
        return 0;

    int patched = 0;
    IMAGE_DATA_DIRECTORY* importDir =
        &nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    if (importDir->VirtualAddress && importDir->Size)
    {
        IMAGE_IMPORT_DESCRIPTOR* imp =
            (IMAGE_IMPORT_DESCRIPTOR*)(base + importDir->VirtualAddress);
        for (; imp->Name; ++imp)
        {
            const char* dllName = (const char*)(base + imp->Name);
            if (lstrcmpiA(dllName, "uxtheme.dll") != 0)
                continue;

            IMAGE_THUNK_DATA* names = (IMAGE_THUNK_DATA*)(base +
                (imp->OriginalFirstThunk ? imp->OriginalFirstThunk : imp->FirstThunk));
            IMAGE_THUNK_DATA* iat = (IMAGE_THUNK_DATA*)(base + imp->FirstThunk);
            PatchThunkTable(base, names, iat);
            ++patched;
        }
    }

    IMAGE_DATA_DIRECTORY* delayDir =
        &nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_DELAY_IMPORT];
    if (delayDir->VirtualAddress && delayDir->Size)
    {
        IMAGE_DELAYLOAD_DESCRIPTOR* desc =
            (IMAGE_DELAYLOAD_DESCRIPTOR*)(base + delayDir->VirtualAddress);
        for (; desc->DllNameRVA; ++desc)
        {
            const char* dllName = (const char*)(base + desc->DllNameRVA);
            if (lstrcmpiA(dllName, "uxtheme.dll") != 0)
                continue;

            IMAGE_THUNK_DATA* names =
                (IMAGE_THUNK_DATA*)(base + desc->ImportNameTableRVA);
            IMAGE_THUNK_DATA* iat =
                (IMAGE_THUNK_DATA*)(base + desc->ImportAddressTableRVA);
            PatchThunkTable(base, names, iat);
            ++patched;
        }
    }

    return patched;
}

static void InstallThemeHooks()
{
    InitThemeFunctions();

    HMODULE modules[1024] = {};
    DWORD needed = 0;
    if (!EnumProcessModules(GetCurrentProcess(), modules, sizeof(modules), &needed))
        return;

    UINT count = needed / sizeof(HMODULE);
    if (count > ARRAYSIZE(modules))
        count = ARRAYSIZE(modules);

    for (UINT i = 0; i < count; ++i)
        PatchModuleImports(modules[i]);
}

static void EnsureThemeHooks()
{
    if (g_themeHooksInstalled)
        return;

    EnterCriticalSection(&g_lock);
    if (!g_themeHooksInstalled)
    {
        PinSelf();
        InstallThemeHooks();
        g_themeHooksInstalled = true;
    }
    LeaveCriticalSection(&g_lock);
}

static void ApplyScrollbarTheme(HWND hwnd)
{
    if (!g_setWindowTheme)
        return;

    if (g_allowDarkModeForWindow)
        g_allowDarkModeForWindow(hwnd, true);
    g_setWindowTheme(hwnd, L"DarkMode_Explorer", nullptr);
}

static void RefreshThemeHooks()
{
    EnterCriticalSection(&g_lock);
    if (!g_themeHooksInstalled)
    {
        PinSelf();
        InstallThemeHooks();
        g_themeHooksInstalled = true;
    }
    else
    {
        InstallThemeHooks();
    }
    LeaveCriticalSection(&g_lock);
}

static bool IsExplorerCabinetClass(HWND hwnd)
{
    wchar_t cls[128] = {};
    if (!GetClassNameW(hwnd, cls, ARRAYSIZE(cls)))
        return false;
    return _wcsicmp(cls, L"CabinetWClass") == 0 ||
           _wcsicmp(cls, L"ExploreWClass") == 0;
}

static bool IsCabinetRoot(HWND hwnd)
{
    return hwnd && GetAncestor(hwnd, GA_ROOT) == hwnd &&
           IsExplorerCabinetClass(hwnd);
}

static bool IsRibbonClass(HWND hwnd)
{
    wchar_t cls[128] = {};
    if (!GetClassNameW(hwnd, cls, ARRAYSIZE(cls)))
        return false;
    return _wcsicmp(cls, L"UIRibbonCommandBar") == 0 ||
           _wcsicmp(cls, L"UIRibbonWorkPane") == 0;
}

static bool IsRibbonAreaClass(HWND hwnd)
{
    wchar_t cls[128] = {};
    if (!GetClassNameW(hwnd, cls, ARRAYSIZE(cls)))
        return false;
    return _wcsicmp(cls, L"UIRibbonCommandBarDock") == 0 ||
           _wcsicmp(cls, L"UIRibbonCommandBar") == 0 ||
           _wcsicmp(cls, L"UIRibbonWorkPane") == 0;
}

struct ExcludeRibbonCtx
{
    HWND parent;
    HDC hdc;
};

static BOOL CALLBACK ExcludeRibbonProc(HWND child, LPARAM lp)
{
    ExcludeRibbonCtx* ctx = (ExcludeRibbonCtx*)lp;
    if (!ctx || !ctx->hdc || !IsWindowVisible(child))
        return TRUE;
    if (!IsRibbonAreaClass(child))
        return TRUE;
    RECT r = {};
    if (!GetWindowRect(child, &r))
        return TRUE;
    MapWindowPoints(nullptr, ctx->parent, (POINT*)&r, 2);
    ExcludeClipRect(ctx->hdc, r.left, r.top, r.right, r.bottom);
    return TRUE;
}

// Exclude the visible ribbon area from the top-level window's dark erase.
// At startup-maximized the ribbon may already be painted when the cabinet
// erases its background; filling over it would leave the ribbon blank until
// the next resize. Other (not yet painted) client children still get covered.
static void ExcludeVisibleRibbon(HWND cabinetRoot, HDC hdc)
{
    ExcludeRibbonCtx ctx = { cabinetRoot, hdc };
    EnumChildWindows(cabinetRoot, ExcludeRibbonProc, (LPARAM)&ctx);
}

// True for the Explorer top-level window and its ribbon child windows in dark
// mode. Those ribbon children erase themselves white during a resize too.
static bool IsDarkEraseTarget(HWND hwnd)
{
    if (!hwnd || !IsDarkModeActive())
        return false;

    if (IsCabinetRoot(hwnd))
        return true;

    if (!IsRibbonClass(hwnd))
        return false;

    HWND root = GetAncestor(hwnd, GA_ROOT);
    return root && root != hwnd && IsExplorerCabinetClass(root);
}

static bool IsEdgeTargetTopLevel(HWND hwnd)
{
    wchar_t proc[128] = {};
    GetCurrentProcessBaseName(proc, ARRAYSIZE(proc));
    if (_wcsicmp(proc, L"msedge.exe") != 0)
        return false;

    wchar_t cls[128] = {};
    if (!GetClassNameW(hwnd, cls, ARRAYSIZE(cls)) ||
        _wcsicmp(cls, L"Chrome_WidgetWin_1") != 0)
        return false;

    if (GetAncestor(hwnd, GA_ROOT) != hwnd)
        return false;
    if (GetWindow(hwnd, GW_OWNER) != nullptr)
        return false;

    LONG_PTR exStyle = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    if (exStyle & WS_EX_TOOLWINDOW)
        return false;

    return true;
}

static bool IsTargetTopLevelWindow(HWND hwnd)
{
    wchar_t cls[128] = {};
    if (!GetClassNameW(hwnd, cls, ARRAYSIZE(cls)))
        return false;

    wchar_t proc[128] = {};
    GetCurrentProcessBaseName(proc, ARRAYSIZE(proc));

    if (_wcsicmp(proc, L"explorer.exe") == 0)
    {
        return _wcsicmp(cls, L"CabinetWClass") == 0 ||
               _wcsicmp(cls, L"ExploreWClass") == 0;
    }

    if (_wcsicmp(proc, L"msedge.exe") == 0)
        return IsEdgeTargetTopLevel(hwnd);

    return false;
}

static SubclassEntry* FindEntry(HWND hwnd)
{
    for (auto& e : g_entries)
    {
        if (e.hwnd == hwnd)
            return &e;
    }
    return nullptr;
}

static BOOL CALLBACK EnumRibbonProc(HWND h, LPARAM)
{
    if (IsRibbonClass(h))
    {
        HWND root = GetAncestor(h, GA_ROOT);
        if (root && root != h && IsExplorerCabinetClass(root))
            InstallSubclass(h);
    }
    return TRUE;
}

static void InstallRibbonSubclasses(HWND cabinetRoot)
{
    if (cabinetRoot && IsCabinetRoot(cabinetRoot))
        EnumChildWindows(cabinetRoot, EnumRibbonProc, 0);
}

// Sleep on a worker thread (independent of the window's message loop) and then
// remove the cloak. Retries briefly so a transient DWM API failure cannot leave
// the window hidden. We only cloak after this thread is created successfully.
static DWORD WINAPI EdgeUncloakThreadProc(LPVOID param)
{
    HWND hwnd = (HWND)param;
    Sleep(kEdgeCloakMs);
    for (int i = 0; i < 25; ++i)
    {
        if (!IsWindow(hwnd))
            return 0;
        BOOL cloak = FALSE;
        if (SUCCEEDED(DwmSetWindowAttribute(hwnd, DWMWA_CLOAK, &cloak,
                                            sizeof(cloak))))
            break;
        Sleep(100);
    }
    return 0;
}

static void TryCloakEdge(HWND hwnd)
{
    // Create the uncloak thread first. If it cannot be created, do not cloak
    // at all: a window must never be left hidden with no worker to reveal it.
    HANDLE th = CreateThread(nullptr, 0, EdgeUncloakThreadProc, hwnd, 0,
                             nullptr);
    if (!th)
        return;
    CloseHandle(th);

    BOOL cloak = TRUE;
    DwmSetWindowAttribute(hwnd, DWMWA_CLOAK, &cloak, sizeof(cloak));
}

static LRESULT CALLBACK TargetSubclassProc(HWND hwnd, UINT msg, WPARAM wParam,
                                          LPARAM lParam)
{
    if (msg == WM_NCDESTROY)
    {
        EnterCriticalSection(&g_lock);
        SubclassEntry* entry = FindEntry(hwnd);
        WNDPROC oldProc = entry ? entry->oldProc : nullptr;
        if (entry)
            *entry = {};
        LeaveCriticalSection(&g_lock);

        if (oldProc)
            return CallWindowProcW(oldProc, hwnd, msg, wParam, lParam);
        return DefWindowProcW(hwnd, msg, wParam, lParam);
    }

    if (msg == WM_ERASEBKGND && IsDarkEraseTarget(hwnd))
    {
        HDC hdc = (HDC)wParam;
        HBRUSH brush = GetDarkBackgroundBrush();
        RECT rc = {};
        if (hdc && brush && GetClientRect(hwnd, &rc))
        {
            if (IsCabinetRoot(hwnd))
            {
                // Fallback: if any ribbon child was missed at creation time,
                // subclass it before erasing. Then erase the whole client
                // dark, except the visible ribbon area that may already hold
                // painted content.
                InstallRibbonSubclasses(hwnd);
                int saved = SaveDC(hdc);
                if (saved)
                {
                    ExcludeVisibleRibbon(hwnd, hdc);
                    FillRect(hdc, &rc, brush);
                    RestoreDC(hdc, saved);
                }
                else
                {
                    FillRect(hdc, &rc, brush);
                }
            }
            else
            {
                FillRect(hdc, &rc, brush);
            }
            return 1;
        }
    }

    if (msg == WM_SHOWWINDOW && wParam == TRUE)
    {
        EnterCriticalSection(&g_lock);
        SubclassEntry* entry = FindEntry(hwnd);
        bool doCloak = entry && !entry->cloakedOnce;
        if (entry && doCloak)
            entry->cloakedOnce = true;
        WNDPROC oldProc = entry ? entry->oldProc : nullptr;
        LeaveCriticalSection(&g_lock);

        if (doCloak && IsExplorerCabinetClass(hwnd))
            RefreshThemeHooks();

        // Window-level cloak is Edge-only. Explorer is never delayed/hidden.
        if (doCloak && IsEdgeTargetTopLevel(hwnd) && IsDarkModeActive())
            TryCloakEdge(hwnd);

        LRESULT res = oldProc
                          ? CallWindowProcW(oldProc, hwnd, msg, wParam, lParam)
                          : DefWindowProcW(hwnd, msg, wParam, lParam);
        if (IsCabinetRoot(hwnd))
            InstallRibbonSubclasses(hwnd);
        return res;
    }

    EnterCriticalSection(&g_lock);
    SubclassEntry* entry = FindEntry(hwnd);
    WNDPROC oldProc = entry ? entry->oldProc : nullptr;
    LeaveCriticalSection(&g_lock);

    LRESULT res = oldProc
                      ? CallWindowProcW(oldProc, hwnd, msg, wParam, lParam)
                      : DefWindowProcW(hwnd, msg, wParam, lParam);

    if (msg == WM_SIZE && IsCabinetRoot(hwnd))
        InstallRibbonSubclasses(hwnd);

    return res;
}

static bool InstallSubclass(HWND hwnd)
{
    PinSelf();

    EnterCriticalSection(&g_lock);
    if (FindEntry(hwnd))
    {
        LeaveCriticalSection(&g_lock);
        return true;
    }

    SubclassEntry* slot = nullptr;
    for (auto& e : g_entries)
    {
        if (!e.hwnd)
        {
            slot = &e;
            break;
        }
    }
    LeaveCriticalSection(&g_lock);

    if (!slot)
        return false;

    SetLastError(0);
    LONG_PTR prev = SetWindowLongPtrW(hwnd, GWLP_WNDPROC, (LONG_PTR)TargetSubclassProc);
    if (prev == 0 && GetLastError() != 0)
        return false;

    EnterCriticalSection(&g_lock);
    slot->hwnd = hwnd;
    slot->oldProc = (WNDPROC)prev;
    slot->cloakedOnce = false;
    LeaveCriticalSection(&g_lock);
    return true;
}

extern "C" __declspec(dllexport) LRESULT CALLBACK CBTProc(int nCode, WPARAM wParam,
                                                         LPARAM lParam)
{
    if (nCode == HCBT_CREATEWND)
    {
        HWND hwnd = (HWND)wParam;
        if (IsCurrentProcessExplorer())
        {
            EnsureThemeHooks();
            wchar_t cls[128] = {};
            if (hwnd && GetClassNameW(hwnd, cls, ARRAYSIZE(cls)))
            {
                if (_wcsicmp(cls, L"ScrollBar") == 0)
                    ApplyScrollbarTheme(hwnd);
                else if (_wcsicmp(cls, L"UIRibbonCommandBar") == 0 ||
                         _wcsicmp(cls, L"UIRibbonWorkPane") == 0)
                    InstallSubclass(hwnd);
            }
        }

        if (hwnd && IsTargetTopLevelWindow(hwnd))
            InstallSubclass(hwnd);
    }
    return CallNextHookEx(nullptr, nCode, wParam, lParam);
}

BOOL APIENTRY DllMain(HMODULE, DWORD reason, LPVOID)
{
    if (reason == DLL_PROCESS_ATTACH)
        InitializeCriticalSection(&g_lock);
    else if (reason == DLL_PROCESS_DETACH)
        DeleteCriticalSection(&g_lock);
    return TRUE;
}
