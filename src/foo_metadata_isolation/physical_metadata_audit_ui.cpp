#include "stdafx.h"
#include "guid.h"
#include "operation_log.h"
#include "physical_metadata_audit.h"
#include "physical_metadata_audit_ui.h"
#include "physical_targets.h"
#include "resource.h"
#include "ui_scaling.h"
#include "ui_tooltips.h"

#include <UIAutomation.h>
#include <wrl/implements.h>
#include <wrl/client.h>
#pragma comment(lib, "Uiautomationcore.lib")
#pragma comment(lib, "OleAut32.lib")

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <limits>
#include <memory>
#include <set>
#include <sstream>
#include <stdexcept>
#include <vector>

#include "audit_result_provider.h"

namespace metadata_isolation {
namespace {

// Keep the standard Edit/MSAA implementation. Expose its selected value
// explicitly for UIA clients when the host supplies only a generic Pane.
class AuditDetailProvider final : public Microsoft::WRL::RuntimeClass<
    Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>,
    IRawElementProviderSimple, IValueProvider> {
public:
    explicit AuditDetailProvider(HWND window) : window_(window) {}

    void detach() noexcept { window_ = nullptr; }
    void set_value(const wchar_t* value) { value_ = value; }

    IFACEMETHODIMP get_ProviderOptions(ProviderOptions* options) override {
        if (!options) return E_POINTER;
        *options = static_cast<ProviderOptions>(ProviderOptions_ServerSideProvider |
            ProviderOptions_UseComThreading);
        return S_OK;
    }
    IFACEMETHODIMP GetPatternProvider(PATTERNID pattern, IUnknown** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        if (!window_) return UIA_E_ELEMENTNOTAVAILABLE;
        if (pattern == UIA_ValuePatternId)
            return QueryInterface(__uuidof(IValueProvider), reinterpret_cast<void**>(result));
        return S_OK;
    }
    IFACEMETHODIMP GetPropertyValue(PROPERTYID property, VARIANT* result) override {
        if (!result) return E_POINTER;
        VariantInit(result);
        if (!window_) return UIA_E_ELEMENTNOTAVAILABLE;
        if (property == UIA_ControlTypePropertyId) {
            result->vt = VT_I4;
            result->lVal = UIA_EditControlTypeId;
        }
        return S_OK;
    }
    IFACEMETHODIMP get_HostRawElementProvider(IRawElementProviderSimple** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        return window_ ? UiaHostProviderFromHwnd(window_, result) : UIA_E_ELEMENTNOTAVAILABLE;
    }
    IFACEMETHODIMP SetValue(LPCWSTR) override { return E_ACCESSDENIED; }
    IFACEMETHODIMP get_IsReadOnly(BOOL* result) override {
        if (!result) return E_POINTER;
        *result = TRUE;
        return S_OK;
    }
    IFACEMETHODIMP get_Value(BSTR* result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        if (!window_) return UIA_E_ELEMENTNOTAVAILABLE;
        // Query the native EDIT at the instant UIA requests its value.
        // The cached provider value can lag behind a keyboard selection change.
        if (!IsWindow(window_)) return UIA_E_ELEMENTNOTAVAILABLE;
        const int length = GetWindowTextLengthW(window_);
        std::vector<wchar_t> text(static_cast<size_t>(length) + 1, L'\0');
        const int copied = GetWindowTextW(window_, text.data(), static_cast<int>(text.size()));
        *result = SysAllocStringLen(text.data(), static_cast<UINT>(copied));
        return *result ? S_OK : E_OUTOFMEMORY;
    }

private:
    HWND window_;
    std::wstring value_;
};

LRESULT CALLBACK detail_accessibility_proc(HWND hwnd, UINT message, WPARAM wp,
        LPARAM lp, UINT_PTR id, DWORD_PTR context) {
    auto* provider = reinterpret_cast<AuditDetailProvider*>(context);
    if (message == WM_GETOBJECT && static_cast<LONG>(lp) == UiaRootObjectId)
        return UiaReturnRawElementProvider(hwnd, wp, lp, provider);
    if (message == WM_NCDESTROY) {
        RemoveWindowSubclass(hwnd, detail_accessibility_proc, id);
        provider->detach();
        disconnect_audit_provider(provider);
        provider->Release();
    }
    return DefSubclassProc(hwnd, message, wp, lp);
}

constexpr UINT WM_AUDIT_START = WM_APP + 0x61;
constexpr UINT WM_AUDIT_PROGRESS = WM_APP + 0x62;
constexpr UINT WM_AUDIT_DONE = WM_APP + 0x63;
#if defined(FB2K_ENABLE_TEST_PROBES)
constexpr UINT WM_AUDIT_TEST_LIBRARY_FAILURE = WM_APP + 0x64;
constexpr UINT WM_AUDIT_TEST_ACTION_REENTRY = WM_APP + 0x65;
constexpr UINT WM_AUDIT_TEST_HIT_TEST = WM_APP + 0x66;
constexpr UINT WM_AUDIT_TEST_PROVIDER_ACTION = WM_APP + 0x67;
constexpr UINT WM_AUDIT_TEST_PHYSICAL_EDITOR = WM_APP + 0x68;
constexpr UINT WM_AUDIT_TEST_DETACH = WM_APP + 0x69;
constexpr UINT WM_AUDIT_TEST_SCAN = WM_APP + 0x6A;
#endif

constexpr int k_filter_problems = 0;
constexpr int k_filter_all = 1;
constexpr int k_filter_empty = 2;
constexpr int k_filter_incomplete = 3;
constexpr int k_filter_mismatch = 4;
constexpr int k_filter_review = 5;
constexpr int k_filter_ok = 6;

enum audit_column : int {
    column_status = 0,
    column_file,
    column_folder,
    column_format,
    column_artist,
    column_album_artist,
    column_album,
    column_date,
    column_genre,
    column_cue_artist,
    column_cue_album,
    column_cue_date,
    column_cue_genre,
    column_missing,
    column_cue_comparison,
    column_count,
};

struct column_definition {
    const wchar_t* title;
    int default_width;
    bool default_visible;
};

constexpr column_definition k_columns[column_count] = {
    {L"Status", 82, true},
    {L"File", 190, true},
    {L"Folder", 220, false},
    {L"Format", 62, false},
    {L"Artist", 150, true},
    {L"Album Artist", 150, true},
    {L"Album", 190, true},
    {L"Date", 82, true},
    {L"Genre", 120, true},
    {L"Cue Performer", 150, false},
    {L"Cue Album", 190, false},
    {L"Cue Date", 82, false},
    {L"Cue Genre", 120, false},
    {L"Missing core fields", 200, true},
    {L"Cue comparison", 230, true},
};

cfg_int g_cfg_audit_win_x(guids::cfg_audit_win_x, -1);
cfg_int g_cfg_audit_win_y(guids::cfg_audit_win_y, -1);
cfg_int g_cfg_audit_win_w(guids::cfg_audit_win_w, 1080);
cfg_int g_cfg_audit_win_h(guids::cfg_audit_win_h, 600);
cfg_bool g_cfg_audit_win_max(guids::cfg_audit_win_max, false);
cfg_int g_cfg_audit_filter(guids::cfg_audit_filter, k_filter_problems);
cfg_int g_cfg_audit_sort_col(guids::cfg_audit_sort_col, column_status);
cfg_int g_cfg_audit_sort_dir(guids::cfg_audit_sort_dir, 1);
cfg_string g_cfg_audit_columns(guids::cfg_audit_columns, "");
cfg_string g_cfg_audit_column_state(guids::cfg_audit_column_state, "");

HWND g_audit_window = nullptr;

// The default is a sentinel *pair*, not a ban on negative virtual-screen
// coordinates. This helper is constexpr so both release and probe builds
// enforce the same monitor-placement semantics.
constexpr bool audit_has_saved_position(std::int64_t x, std::int64_t y) noexcept {
    return x != -1 || y != -1;
}
static_assert(!audit_has_saved_position(-1, -1));
static_assert(audit_has_saved_position(-1920, 250));
static_assert(audit_has_saved_position(100, -1080));

// Persisted cfg_int is 64-bit; UI filter and sort indices are native int.
// Validate range before narrowing. Invalid filter values retain the existing
// Problems default, while out-of-range sort columns clamp to visible bounds.
constexpr int audit_valid_filter(std::int64_t stored) noexcept {
    return (stored >= k_filter_problems && stored <= k_filter_ok)
        ? static_cast<int>(stored) : k_filter_problems;
}
constexpr int audit_valid_sort_column(std::int64_t stored) noexcept {
    return static_cast<int>(std::clamp<std::int64_t>(
        stored, column_status, column_count - 1));
}
static_assert(audit_valid_filter(-100) == k_filter_problems);
static_assert(audit_valid_filter(999) == k_filter_problems);
static_assert(audit_valid_filter(k_filter_ok) == k_filter_ok);
static_assert(audit_valid_sort_column(-100) == column_status);
static_assert(audit_valid_sort_column(999) == column_count - 1);

#if defined(FB2K_ENABLE_TEST_PROBES)
// Only synthetic CI snapshots. Never record paths, metadata or user values.
std::atomic_bool g_audit_probe_columns_pass{false};
std::string g_audit_probe_columns_detail;
std::atomic_size_t g_audit_probe_model_rows{0};
std::atomic_size_t g_audit_probe_filtered_rows{0};
std::atomic_int g_audit_probe_native_rows{-1};
std::atomic_int g_audit_probe_filter{-1};
std::atomic_bool g_audit_probe_list_visible{false};
std::atomic_int g_audit_probe_insert_result{-999};
std::atomic_int g_audit_probe_insert_error{-1};
std::atomic_int g_audit_probe_list_style{-1};
std::atomic_int g_audit_probe_list_unicode{-1};
std::atomic_int g_audit_probe_resolved_valid{-1};
std::atomic_int g_audit_probe_cached_valid{-1};
std::atomic_int g_audit_probe_handles_equal{-1};
std::atomic_int g_audit_probe_actual_rows{-1};
std::atomic<std::uint64_t> g_audit_probe_selection_snapshots{0};
#endif

enum class audit_scope {
    library,
    selection,
};

struct audit_path_less {
    bool operator()(const std::string& left, const std::string& right) const {
        return metadb::path_compare(left.c_str(), right.c_str()) < 0;
    }
};


void show_error(const char* heading, const std::string& detail) {
    pfc::string_formatter message;
    message << heading;
    if (!detail.empty()) message << "\n\n" << detail.c_str();
    popup_message::g_show(message, "Metadata Isolation");
}

std::vector<int> parse_int_list(const char* value) {
    std::vector<int> output;
    if (value == nullptr) return output;
    std::stringstream stream(value);
    std::string part;
    while (std::getline(stream, part, ',')) {
        try {
            size_t consumed = 0;
            const int parsed = std::stoi(part, &consumed);
            if (consumed != part.size()) return {};
            output.push_back(parsed);
        } catch (...) {
            return {};
        }
    }
    return output;
}

std::string join_int_list(const std::vector<int>& values) {
    std::ostringstream stream;
    for (size_t index = 0; index < values.size(); ++index) {
        if (index != 0) stream << ',';
        stream << values[index];
    }
    return stream.str();
}

void set_text(HWND window, int id, const char* utf8) {
    pfc::stringcvt::string_wide_from_utf8 wide(utf8 == nullptr ? "" : utf8);
    SetDlgItemTextW(window, id, wide);
}

std::string cue_comparison_text(const physical_audit_row& row) {
    if (row.review_reason.empty()) return row.cue_differences;
    if (row.cue_differences.empty()) return std::string("Review: ") + row.review_reason;
    return row.cue_differences + "; Review: " + row.review_reason;
}

std::string tsv_cell(std::string value) {
    for (char& ch : value) {
        if (ch == '\t' || ch == '\r' || ch == '\n') ch = ' ';
    }
    return value;
}

std::string row_tooltip_text(const physical_audit_row& row) {
    std::ostringstream output;
    output << physical_audit_status_name(row.status) << " - " << row.file_name;
    if (!row.missing_fields.empty()) output << "\nMissing: " << row.missing_fields;
    const std::string comparison = cue_comparison_text(row);
    if (!comparison.empty()) output << "\nCue comparison: " << comparison;
    if (!row.album.empty()) output << "\nAlbum: " << row.album;
    if (!row.album_artist.empty()) output << "\nAlbum Artist: " << row.album_artist;
    else if (!row.artist.empty()) output << "\nArtist: " << row.artist;
    if (!row.date.empty()) output << "\nDate: " << row.date;
    if (!row.genre.empty()) output << "\nGenre: " << row.genre;
    if (!row.cue_artist.empty()) output << "\nCue Performer: " << row.cue_artist;
    if (!row.cue_album.empty()) output << "\nCue Album: " << row.cue_album;
    if (!row.cue_date.empty()) output << "\nCue Date: " << row.cue_date;
    if (!row.cue_genre.empty()) output << "\nCue Genre: " << row.cue_genre;
    if (!row.folder.empty()) output << "\nFolder: " << row.folder;
    return output.str();
}

const std::string& column_value_ref(
    const physical_audit_row& row,
    int column,
    std::string& scratch) {
    switch (column) {
    case column_file: return row.file_name;
    case column_folder: return row.folder;
    case column_format: return row.format;
    case column_artist: return row.artist;
    case column_album_artist: return row.album_artist;
    case column_album: return row.album;
    case column_date: return row.date;
    case column_genre: return row.genre;
    case column_cue_artist: return row.cue_artist;
    case column_cue_album: return row.cue_album;
    case column_cue_date: return row.cue_date;
    case column_cue_genre: return row.cue_genre;
    case column_missing: return row.missing_fields;
    case column_cue_comparison:
        scratch = cue_comparison_text(row);
        return scratch;
    case column_status:
    default:
        scratch = physical_audit_status_name(row.status);
        return scratch;
    }
}

bool filter_matches(const physical_audit_row& row, int filter) {
    switch (filter) {
    case k_filter_all: return true;
    case k_filter_empty: return row.status == physical_audit_status::empty;
    case k_filter_incomplete: return row.status == physical_audit_status::incomplete;
    case k_filter_mismatch: return row.status == physical_audit_status::mismatch;
    case k_filter_review: return row.status == physical_audit_status::review;
    case k_filter_ok: return row.status == physical_audit_status::ok;
    case k_filter_problems:
    default:
        return physical_audit_status_is_problem(row.status);
    }
}

int compare_rows(const physical_audit_row& left, const physical_audit_row& right, int column) {
    if (column == column_status) {
        const int a = static_cast<int>(left.status);
        const int b = static_cast<int>(right.status);
        if (a < b) return -1;
        if (a > b) return 1;
        return metadb::path_compare(left.path.c_str(), right.path.c_str());
    }
    std::string left_scratch;
    std::string right_scratch;
    const std::string& a = column_value_ref(left, column, left_scratch);
    const std::string& b = column_value_ref(right, column, right_scratch);
    const int value = stricmp_utf8(a.c_str(), b.c_str());
    if (value != 0) return value;
    return metadb::path_compare(left.path.c_str(), right.path.c_str());
}

std::atomic<std::uint64_t> g_audit_scan_tokens{0};

void post_scan_message(HWND window, UINT message, std::uint64_t token) {
    // Split the complete token on both architectures; neither progress nor
    // completion may address a scan by a reusable native HWND alone.
    PostMessageW(window, message,
        static_cast<WPARAM>(static_cast<std::uint32_t>(token)),
        static_cast<LPARAM>(static_cast<std::uint32_t>(token >> 32)));
}

struct scan_state {
    explicit scan_state(audit_scope source_scope)
        : token(++g_audit_scan_tokens), scope(source_scope), logger("physical_metadata_audit", "PHYSICAL_READ_ONLY") {}

    const std::uint64_t token;
    audit_scope scope;
    metadb_handle_list source_items;
    physical_audit_batch batch;
    size_t mapping_rejected = 0;
    std::atomic_size_t progress_done{0};
    std::atomic_size_t progress_total{0};
    std::atomic_bool cancel_requested{false};
    std::atomic_bool completed{false};
    std::atomic_bool completion_aborted{false};
    std::string error;
    operation_logger logger;
};

class audit_window {
public:
    audit_window(audit_scope scope, metadb_handle_list_cref seed)
        : m_scope(scope), m_seed(seed) {
        for (int index = 0; index < column_count; ++index) {
            m_column_visible[index] = k_columns[index].default_visible;
            m_column_widths[index] = k_columns[index].default_width;
        }
    }

    int show_command() const noexcept {
        return g_cfg_audit_win_max ? SW_SHOWMAXIMIZED : SW_SHOW;
    }

    INT_PTR on_init(HWND window) {
        m_window = window;
        m_list = GetDlgItem(window, IDC_AUDIT_RESULTS);
        m_progress = GetDlgItem(window, IDC_AUDIT_PROGRESS);
        m_accessible_detail = GetDlgItem(window, IDC_AUDIT_ACCESSIBLE_DETAIL);
        m_detail_provider = Microsoft::WRL::Make<AuditDetailProvider>(m_accessible_detail);
        if (m_detail_provider && SetWindowSubclass(m_accessible_detail,
                detail_accessibility_proc, 1, reinterpret_cast<DWORD_PTR>(m_detail_provider.Get()))) {
            m_detail_provider->AddRef(); // Released at child WM_NCDESTROY.
        }
        m_dpi = ui::detect_window_dpi(window);
        if (m_dpi == 0) m_dpi = 96;

        INITCOMMONCONTROLSEX controls = {
            sizeof(controls),
            ICC_LISTVIEW_CLASSES | ICC_PROGRESS_CLASS | ICC_WIN95_CLASSES};
        InitCommonControlsEx(&controls);

        const HWND main_window = core_api::get_main_window();
        const HICON big_icon = reinterpret_cast<HICON>(
            SendMessageW(main_window, WM_GETICON, ICON_BIG, 0));
        const HICON small_icon = reinterpret_cast<HICON>(
            SendMessageW(main_window, WM_GETICON, ICON_SMALL, 0));
        if (big_icon != nullptr) SendMessageW(window, WM_SETICON, ICON_BIG, reinterpret_cast<LPARAM>(big_icon));
        if (small_icon != nullptr) SendMessageW(window, WM_SETICON, ICON_SMALL, reinterpret_cast<LPARAM>(small_icon));

        m_dark.AddDialogWithControls(window);
        m_tooltips.initialize(window, physical_audit_tooltip_definitions());
        if (m_tooltips.window() != nullptr) m_dark.AddCtrlAuto(m_tooltips.window());

        initialize_result_columns();
        setup_filter();
        restore_geometry();
        layout();

        EnableWindow(GetDlgItem(window, IDC_AUDIT_CANCEL), FALSE);
        EnableWindow(GetDlgItem(window, IDC_AUDIT_EDIT_PHYSICAL), FALSE);
        ShowWindow(m_progress, SW_HIDE);
        SetWindowTextW(m_accessible_detail, L"No result selected.");
        if (m_detail_provider) m_detail_provider->set_value(L"No result selected.");
        set_text(
            window,
            IDC_AUDIT_STATUS,
            m_scope == audit_scope::library
                ? "Ready to audit embedded-Cue files in the Media Library."
                : "Ready to audit the selected physical source files.");

        modeless_dialog_manager::g_add(window);
        m_modeless_registered = true;
        PostMessageW(window, WM_AUDIT_START, 0, 0);
        return TRUE;
    }

    void request_scope(audit_scope scope, metadb_handle_list_cref seed) {
        if (m_scan) {
            m_pending_scope = scope;
            m_pending_seed = seed;
            m_pending_scan = true;
            // A pending scope supersedes the previous physical targets now,
            // even if the old read-only worker takes time to cancel.
            m_rows.clear();
            refresh_list(false);
            cancel_scan();
            set_text(
                m_window,
                IDC_AUDIT_STATUS,
                "Changing audit scope; cancelling the current read-only scan...");
            return;
        }
        m_scope = scope;
        m_seed = seed;
        on_start_scan();
    }

    void on_start_scan() {
        if (m_scan) return;

        auto state = std::make_shared<scan_state>(m_scope);
        if (m_scope == audit_scope::library) {
            try {
#if defined(FB2K_ENABLE_TEST_PROBES)
                if (m_test_fail_next_library_enumeration) {
                    m_test_fail_next_library_enumeration = false;
                    throw std::runtime_error("Synthetic CI library enumeration failure");
                }
#endif
                library_manager::get()->get_all_items(state->source_items);
            } catch (const std::exception& error) {
                // The requested library scope has already replaced the prior
                // selection. Never leave its old physical targets actionable
                // when enumeration fails before the normal scan reset.
                m_rows.clear();
                refresh_list(false);
                EnableWindow(GetDlgItem(m_window, IDC_AUDIT_RESCAN), TRUE);
                EnableWindow(GetDlgItem(m_window, IDC_AUDIT_CANCEL), FALSE);
                set_text(m_window, IDC_AUDIT_STATUS,
                    "Media Library enumeration failed; no audit results are available.");
#if defined(FB2K_ENABLE_TEST_PROBES)
                // Keep the synthetic host probe nonmodal; production errors still notify.
                if (std::string(error.what()) == "Synthetic CI library enumeration failure") return;
#endif
                show_error("The Media Library could not be enumerated.", error.what());
                return;
            }
        } else {
            state->source_items = m_seed;
        }

        if (state->source_items.get_count() == 0) {
            // An empty scope replaces the previous result set. Invalidate the
            // physical targets before returning, including after a cancelled
            // scan switches to an empty selection. refresh_list() clears the
            // native selection, accessible detail and Edit eligibility.
            m_rows.clear();
            refresh_list(false);
            EnableWindow(GetDlgItem(m_window, IDC_AUDIT_RESCAN), TRUE);
            EnableWindow(GetDlgItem(m_window, IDC_AUDIT_CANCEL), FALSE);
            set_text(m_window, IDC_AUDIT_STATUS, "Nothing to audit in the current scope.");
            return;
        }

        // A new nonempty scope must not display the previous scope's physical
        // targets while the asynchronous read-only scan is running. Clearing
        // the model and native ListView also invalidates the selected-result
        // accessible value; the new batch is published only on completion.
        m_rows.clear();
        refresh_list(false);

        m_scan = state;
        m_last_scan_token = state->token;
        m_close_when_done = false;
        set_scan_busy(true);
        EnableWindow(GetDlgItem(m_window, IDC_AUDIT_RESCAN), FALSE);
        EnableWindow(GetDlgItem(m_window, IDC_AUDIT_CANCEL), TRUE);
        EnableWindow(GetDlgItem(m_window, IDC_AUDIT_EDIT_PHYSICAL), FALSE);
        set_text(m_window, IDC_AUDIT_STATUS, "Scanning physical metadata...");

        state->logger.standard(
            "audit.begin",
            {
                log_token("scope", m_scope == audit_scope::library ? "LIBRARY" : "SELECTION"),
                log_count("input_handles", state->source_items.get_count()),
                log_flag("read_only", true),
            });

#if defined(FB2K_ENABLE_TEST_PROBES)
        if (m_test_hold_scan_completion) {
            // A correctly addressed premature notification must not publish
            // an uncompleted worker. This happens before the worker starts.
            SendMessageW(m_window, WM_AUDIT_DONE,
                static_cast<WPARAM>(static_cast<std::uint32_t>(state->token)),
                static_cast<LPARAM>(static_cast<std::uint32_t>(state->token >> 32)));
        }
#endif
        const HWND target_window = m_window;
        service_ptr_t<threaded_process_callback_lambda> worker;

        // threaded_process_callback_lambda::create() overload order is init/run/done;
        // construct explicitly so completion is guaranteed on the main thread.
        worker = threaded_process_callback_lambda::create(
            [](threaded_process_callback::ctx_t) {},
            [state, target_window](threaded_process_status& status, abort_callback& abort) {
                try {
                    post_scan_message(target_window, WM_AUDIT_PROGRESS, state->token);
                    metadb_handle_list candidates;
                    std::set<std::string, audit_path_less> candidate_paths;
                    const size_t source_count = state->source_items.get_count();
                    status.set_progress(0, source_count);
                    for (size_t index = 0; index < source_count; ++index) {
                        abort.check();
                        if (state->cancel_requested.load()) throw exception_aborted();
                        const metadb_handle_ptr item = state->source_items[index];
                        bool include = state->scope == audit_scope::selection;
                        if (!include && item->get_subsong_index() != 0) include = true;
                        if (!include) {
                            metadb_info_container::ptr info;
                            if (item->get_info_ref(info) &&
                                info->info().meta_find("CUESHEET") != SIZE_MAX) {
                                include = true;
                            }
                        }
                        if (include && candidate_paths.emplace(item->get_path()).second) {
                            candidates.add_item(item);
                        }
                    }
                    const physical_target_map mapping = map_to_physical_targets(candidates);
                    state->mapping_rejected = mapping.rejected_count;
                    state->progress_total.store(mapping.handles.get_count());
                    post_scan_message(target_window, WM_AUDIT_PROGRESS, state->token);
                    state->batch = audit_physical_metadata(
                        mapping.handles,
                        status,
                        abort,
                        [state, target_window](size_t done, size_t total) {
                            if (state->cancel_requested.load()) throw exception_aborted();
                            state->progress_done.store(done);
                            state->progress_total.store(total);
                            if ((done & 0x0Fu) == 0 || done == total) {
                                post_scan_message(target_window, WM_AUDIT_PROGRESS, state->token);
                            }
                        });
                } catch (const exception_aborted&) {
                    throw;
                } catch (const std::exception& error) {
                    state->error = error.what();
                }
            },
            [state, target_window](threaded_process_callback::ctx_t, bool aborted) {
                state->completion_aborted.store(aborted, std::memory_order_relaxed);
                state->completed.store(true, std::memory_order_release);
                post_scan_message(target_window, WM_AUDIT_DONE, state->token);
            });

        threaded_process::g_run_modeless(
            worker,
            threaded_process::flag_silent,
            m_window,
            "Metadata Isolation physical metadata audit");
    }

    void on_progress(size_t done, size_t total) {
        if (!m_scan) return;
        pfc::string_formatter text;
        if (total == 0) {
            text << "Finding embedded-Cue physical sources...";
        } else {
            text << "Scanning physical metadata: " << done << " / " << total;
        }
        set_text(m_window, IDC_AUDIT_STATUS, text.c_str());
    }

    void on_scan_done(bool aborted) {
        if (!m_scan) return;
        const auto state = m_scan;
        m_scan.reset();
        set_scan_busy(false);

        EnableWindow(GetDlgItem(m_window, IDC_AUDIT_RESCAN), TRUE);
        EnableWindow(GetDlgItem(m_window, IDC_AUDIT_CANCEL), FALSE);

        if (aborted || state->cancel_requested.load()) {
            state->logger.finish(
                "CANCELLED",
                m_pending_scan ? "SCOPE_CHANGED" : "USER_CANCELLED",
                {log_flag("read_only", true)});
            if (m_close_when_done) {
                save_state();
                DestroyWindow(m_window);
                return;
            }
            if (m_pending_scan) {
                m_scope = m_pending_scope;
                m_seed = m_pending_seed;
                m_pending_seed.remove_all();
                m_pending_scan = false;
                set_text(m_window, IDC_AUDIT_STATUS, "Starting requested audit scope...");
                on_start_scan();
                return;
            }
            set_text(m_window, IDC_AUDIT_STATUS, "Audit cancelled. No metadata was written.");
            return;
        }
        if (!state->error.empty()) {
            set_text(m_window, IDC_AUDIT_STATUS, "Audit failed. No metadata was written.");
            state->logger.finish(
                "FAILED",
                "AUDIT_READ_FAILED",
                {log_flag("read_only", true)});
            show_error("The physical metadata audit failed.", state->error);
            if (m_close_when_done) { save_state(); DestroyWindow(m_window); }
            return;
        }

        m_rows = std::move(state->batch.rows);
        refresh_list(false);

        size_t ok = 0, empty = 0, incomplete = 0, mismatch = 0, review = 0;
        for (const auto& row : m_rows) {
            switch (row.status) {
            case physical_audit_status::ok: ++ok; break;
            case physical_audit_status::empty: ++empty; break;
            case physical_audit_status::incomplete: ++incomplete; break;
            case physical_audit_status::mismatch: ++mismatch; break;
            case physical_audit_status::review: ++review; break;
            }
        }

        pfc::string_formatter summary;
        summary << "Audited " << state->batch.textual_cue_sources
                << " embedded-Cue physical files: "
                << (empty + incomplete + mismatch + review) << " problems, "
                << ok << " OK";
        if (state->mapping_rejected != 0) {
            summary << "; " << state->mapping_rejected << " non-local/unmappable items skipped";
        }
        if (state->batch.read_failures != 0) {
            summary << "; " << state->batch.read_failures << " read failures require review";
        }
        set_text(m_window, IDC_AUDIT_STATUS, summary.c_str());

        state->logger.finish(
            "SUCCESS",
            nullptr,
            {
                log_count("mapped_sources", state->batch.mapped_sources),
                log_count("embedded_cue_sources", state->batch.textual_cue_sources),
                log_count("problems", empty + incomplete + mismatch + review),
                log_count("ok", ok),
                log_count("empty", empty),
                log_count("incomplete", incomplete),
                log_count("mismatch", mismatch),
                log_count("review", review),
                log_count("mapping_rejected", state->mapping_rejected),
                log_count("read_failures", state->batch.read_failures),
                log_flag("read_only", true),
            });

        update_edit_enabled();
        if (m_close_when_done) { save_state(); DestroyWindow(m_window); }
    }

    void set_scan_busy(bool active) {
        if (m_progress == nullptr) return;
        SendMessageW(m_progress, PBM_SETMARQUEE, active ? TRUE : FALSE, active ? 30 : 0);
        ShowWindow(m_progress, active ? SW_SHOW : SW_HIDE);
    }

    void cancel_scan() {
        if (!m_scan) return;
        m_scan->cancel_requested.store(true);
        EnableWindow(GetDlgItem(m_window, IDC_AUDIT_CANCEL), FALSE);
        set_text(m_window, IDC_AUDIT_STATUS, "Cancelling read-only audit...");
    }

    void close() {
        if (m_scan) {
            m_close_when_done = true;
            cancel_scan();
            return;
        }
        save_state();
        DestroyWindow(m_window);
    }

    bool result_input_available() const {
        return !m_refreshing_list && m_result_provider &&
            m_result_provider->window() == m_list &&
            SUCCEEDED(m_result_provider->action_status());
    }

    void edit_selected_physical() {
        if (m_scan) return;
        if (m_result_provider && m_result_provider->bulk_selection()) return;
        if (!result_input_available()) return;
        const auto provider = m_result_provider;
        const auto generation = provider->generation();
        const auto selection_revision = provider->selection_revision();
        const int expected = ListView_GetSelectedCount(m_list);
        metadb_handle_list selected;
        int item = -1;
        while ((item = ListView_GetNextItem(m_list, item, LVNI_SELECTED)) >= 0) {
            LVITEMW entry = {};
            entry.mask = LVIF_PARAM;
            entry.iItem = item;
            if (!ListView_GetItem(m_list, &entry)) return;
            // A valid model index can still belong to another displayed row.
            // Bind every selected native item to this provider generation's
            // exact row identity before any physical editor is dispatched.
            if (static_cast<size_t>(item) >= provider->items().size() ||
                provider->items()[static_cast<size_t>(item)].model != entry.lParam) return;
            const size_t row_index = static_cast<size_t>(entry.lParam);
            if (row_index >= m_rows.size() || m_rows[row_index].target.is_empty() ||
                m_rows[row_index].target->get_subsong_index() != 0) return;
            selected.add_item(m_rows[row_index].target);
        }
        // Never open a partial selection or a newly rebuilt row generation.
        if (selected.get_count() == 0 || selected.get_count() != static_cast<size_t>(expected) ||
            m_scan || !result_input_available() || m_result_provider.Get() != provider.Get() ||
            provider->generation() != generation ||
            provider->selection_revision() != selection_revision ||
            ListView_GetSelectedCount(m_list) != expected ||
            provider->generation() != generation ||
            provider->selection_revision() != selection_revision) return;
#if defined(FB2K_ENABLE_TEST_PROBES)
        ++m_test_physical_editor_dispatches;
        m_test_physical_editor_targets = selected.get_count();
        m_test_physical_editor_virtual_targets = 0;
        for (const auto& target : selected)
            if (target->get_subsong_index() != 0) ++m_test_physical_editor_virtual_targets;
#endif
        if (!standard_commands::context_file_properties(selected, ::contextmenu_item::caller_undefined)) {
            popup_message::g_show(
                "foobar2000 did not open Properties for the selected physical files.",
                "Metadata Isolation");
        }
    }

    void copy_selected() {
        if (m_scan || !result_input_available()) return;
        if (m_result_provider->bulk_selection()) return;
        const auto provider = m_result_provider;
        const auto generation = provider->generation();
        const auto revision = provider->selection_revision();
        const int expected = ListView_GetSelectedCount(m_list);
        if (expected <= 0) return;
        const auto current = [&] {
            return !m_scan && result_input_available() && m_result_provider.Get() == provider.Get() &&
                provider->generation() == generation && provider->selection_revision() == revision &&
                ListView_GetSelectedCount(m_list) == expected &&
                provider->generation() == generation && provider->selection_revision() == revision;
        };
        int copied = 0;
        std::string output =
            "Status\tFile\tFolder\tFormat\tArtist\tAlbum Artist\tAlbum\tDate\tGenre\tCue Performer\tCue Album\tCue Date\tCue Genre\tMissing core fields\tCue comparison\r\n";
        int item = -1;
        while ((item = ListView_GetNextItem(m_list, item, LVNI_SELECTED)) >= 0) {
            LVITEMW entry = {};
            entry.mask = LVIF_PARAM;
            entry.iItem = item;
            if (!ListView_GetItem(m_list, &entry) ||
                static_cast<size_t>(item) >= provider->items().size() ||
                provider->items()[static_cast<size_t>(item)].model != entry.lParam) return;
            const size_t row_index = static_cast<size_t>(entry.lParam);
            if (row_index >= m_rows.size()) return;
            const auto& row = m_rows[row_index];
            const std::string issue = cue_comparison_text(row);
            output += physical_audit_status_name(row.status);
            output += '\t'; output += tsv_cell(row.file_name);
            output += '\t'; output += tsv_cell(row.folder);
            output += '\t'; output += tsv_cell(row.format);
            output += '\t'; output += tsv_cell(row.artist);
            output += '\t'; output += tsv_cell(row.album_artist);
            output += '\t'; output += tsv_cell(row.album);
            output += '\t'; output += tsv_cell(row.date);
            output += '\t'; output += tsv_cell(row.genre);
            output += '\t'; output += tsv_cell(row.cue_artist);
            output += '\t'; output += tsv_cell(row.cue_album);
            output += '\t'; output += tsv_cell(row.cue_date);
            output += '\t'; output += tsv_cell(row.cue_genre);
            output += '\t'; output += tsv_cell(row.missing_fields);
            output += '\t'; output += tsv_cell(issue);
            output += "\r\n";
            ++copied;
        }
        // Do not replace the clipboard with a header or a surviving subset.
        if (copied != expected || !current()) return;

        pfc::stringcvt::string_wide_from_utf8 wide(output.c_str());
        const size_t bytes = (wcslen(static_cast<const wchar_t*>(wide)) + 1) * sizeof(wchar_t);
        HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, bytes);
        if (memory == nullptr) return;
        void* destination = GlobalLock(memory);
        if (destination == nullptr) {
            GlobalFree(memory);
            return;
        }
        memcpy(destination, static_cast<const wchar_t*>(wide), bytes);
        GlobalUnlock(memory);

        if (!OpenClipboard(m_window)) {
            GlobalFree(memory);
            return;
        }
        // Opening the clipboard can cross a native boundary. Validate again
        // before clearing its previous contents.
        if (!current() || !EmptyClipboard()) {
            CloseClipboard();
            GlobalFree(memory);
            return;
        }
        if (SetClipboardData(CF_UNICODETEXT, memory) == nullptr) GlobalFree(memory);
        CloseClipboard();
    }

    void select_all() {
        if (m_scan || !result_input_available()) return;
        const auto provider = m_result_provider;
        const auto generation = provider->generation();
        const HWND list = m_list;
        const int count = ListView_GetItemCount(list);
        if (count <= 0) return;
        const auto current = [&] {
            // The child provider detaches before its Audit dialog is deleted.
            // Check the pinned provider before touching window-owner members.
            return provider->available() && provider->window() == list &&
                provider->generation() == generation &&
                !m_scan && result_input_available() && m_result_provider.Get() == provider.Get() &&
                provider->items().size() == static_cast<size_t>(count) &&
                ListView_GetItemCount(list) == count && provider->generation() == generation;
        };
        const auto matches = [&](int index) {
            LVITEMW item = {};
            item.mask = LVIF_PARAM;
            item.iItem = index;
            return ListView_GetItem(list, &item) && current() &&
                provider->items()[static_cast<size_t>(index)].model == item.lParam;
        };
        if (!current() || ListView_GetSelectedCount(list) == count) return;
        // Validate the entire visible model before changing any selection.
        for (int index = 0; index < count; ++index)
            if (!matches(index)) return;
        if (!provider->begin_bulk_selection()) return;
        struct bulk_reset {
            AuditResultList* provider;
            ~bulk_reset() { if (provider) provider->end_bulk_selection(); }
            bool finish() {
                AuditResultList* value = provider;
                provider = nullptr;
                return value->end_bulk_selection();
            }
        } bulk{provider.Get()};
        for (int index = 0; index < count; ++index) {
            if (!current() || !matches(index)) break;
            const bool was_selected = ListView_GetItemState(list, index, LVIS_SELECTED) != 0;
            const auto revision = provider->selection_revision();
            if (!current()) break;
            ListView_SetItemState(list, index, LVIS_SELECTED, LVIS_SELECTED);
            // A native notification can rebuild the rows or replace selection.
            // Stop before applying cached indices after either kind of reentry.
            if (!current() ||
                provider->selection_revision() != revision + (was_selected ? 0 : 1)) break;
        }
        const bool changed = bulk.finish();
        // Pin the child provider through callbacks, and never access a deleted
        // Audit owner. Recreated children publish through their own refresh.
        if (!provider->available()) return;
        if (m_result_provider.Get() == provider.Get()) update_edit_enabled();
        if (changed && provider->available())
            UiaRaiseAutomationEvent(provider.Get(), UIA_Selection_InvalidatedEventId);
    }

    void on_column_click(int column) {
        int direction = g_cfg_audit_sort_dir < 0 ? -1 : 1;
        if (g_cfg_audit_sort_col == column) direction = -direction;
        else direction = 1;
        g_cfg_audit_sort_col = column;
        g_cfg_audit_sort_dir = direction;
        refresh_list(true);
    }

    void on_filter_changed() {
        const int value = static_cast<int>(
            SendDlgItemMessageW(m_window, IDC_AUDIT_FILTER, CB_GETCURSEL, 0, 0));
        if (value < k_filter_problems || value > k_filter_ok) return;
        g_cfg_audit_filter = value;
        refresh_list(true);
    }

    bool snapshot_selected_models(std::vector<size_t>& selected) const {
#if defined(FB2K_ENABLE_TEST_PROBES)
        ++g_audit_probe_selection_snapshots;
#endif
        selected.clear();
        const auto provider = m_result_provider;
        if (!provider || !provider->available() || provider->window() != m_list) return false;
        const auto generation = provider->generation();
        const auto revision = provider->selection_revision();
        const HWND list = m_list;
        const int expected = ListView_GetSelectedCount(list);
        const auto current = [&] {
            return provider->available() && provider->window() == list &&
                provider->generation() == generation && provider->selection_revision() == revision &&
                m_result_provider.Get() == provider.Get() && m_list == list &&
                provider->items().size() == static_cast<size_t>(ListView_GetItemCount(list)) &&
                ListView_GetSelectedCount(list) == expected &&
                provider->generation() == generation && provider->selection_revision() == revision;
        };
        bool valid = current();
        int item = -1;
        while (valid && (item = ListView_GetNextItem(list, item, LVNI_SELECTED)) >= 0) {
            LVITEMW entry = {};
            entry.mask = LVIF_PARAM;
            entry.iItem = item;
            valid = current() && selected.size() < static_cast<size_t>(expected) &&
                static_cast<size_t>(item) < provider->items().size() &&
                ListView_GetItem(list, &entry) && current() &&
                provider->items()[static_cast<size_t>(item)].model == entry.lParam &&
                static_cast<size_t>(entry.lParam) < m_rows.size();
            if (valid) selected.push_back(static_cast<size_t>(entry.lParam));
        }
        // Never publish a surviving subset or a retargeted physical model.
        if (!valid || selected.size() != static_cast<size_t>(expected) || !current()) {
            selected.clear();
            return false;
        }
        return true;
    }

    void update_accessible_result_detail() {
        // Native ListView rows are exposed via MSAA, but the hosted Windows
        // UIA provider may expose zero ListItem/DataItem children. Mirror the
        // selected row's essential metadata to an ordinary read-only Windows
        // EDIT control. It exposes native text and MSAA value semantics, so
        // keyboard users can Tab to and copy the selected result even where
        // the host UIA provider does not expose ListView children or an EDIT
        // ValuePattern. Do not claim full UIA/screen-reader qualification.
        if (m_accessible_detail == nullptr || !IsWindow(m_accessible_detail)) return;
        std::vector<size_t> selected;
        const bool trusted = snapshot_selected_models(selected);
        const int count = ListView_GetSelectedCount(m_list);
        pfc::string_formatter detail;
        if (!trusted) {
            detail << (count > 1 ? "Selected results are unavailable." : "Selected result is unavailable.");
        } else if (count == 0) {
            detail << "No result selected.";
        } else if (count != 1) {
            detail << count << " results selected. Select one to read its details.";
        } else {
            const auto& row = m_rows[selected.front()];
            detail << "Selected result: " << physical_audit_status_name(row.status)
                   << ". File: " << row.file_name.c_str();
            if (!row.missing_fields.empty())
                detail << ". Missing core fields: " << row.missing_fields.c_str();
            const std::string comparison = cue_comparison_text(row);
            if (!comparison.empty())
                detail << ". Cue comparison: " << comparison.c_str();
        }
        pfc::stringcvt::string_wide_from_utf8 wide(detail.c_str());
        if (m_detail_provider) m_detail_provider->set_value(static_cast<const wchar_t*>(wide));
        SetWindowTextW(m_accessible_detail, static_cast<const wchar_t*>(wide));
        // This notifies MSAA listeners of a genuine Windows EDIT value change.
        // UIA/screenreader support is asserted independently in host tests.
        NotifyWinEvent(EVENT_OBJECT_VALUECHANGE, m_accessible_detail,
                       OBJID_CLIENT, CHILDID_SELF);
    }

    void update_edit_enabled() {
        const auto provider = m_result_provider;
        std::vector<size_t> selected;
        const bool trusted = snapshot_selected_models(selected);
        bool editable = !m_scan && trusted && !selected.empty();
        for (const size_t index : selected) {
            if (m_rows[index].target.is_empty() || m_rows[index].target->get_subsong_index() != 0)
                editable = false;
        }
        EnableWindow(GetDlgItem(m_window, IDC_AUDIT_EDIT_PHYSICAL), editable);
        // The native enable callback can retire this dialog's child provider.
        if (provider && !provider->available()) return;
        // Re-read the live selection after the native control-state change.
        update_accessible_result_detail();
    }

    void show_column_menu(POINT point) {
        HMENU menu = CreatePopupMenu();
        if (menu == nullptr) return;
        int visible_count = 0;
        for (bool visible : m_column_visible) if (visible) ++visible_count;
        for (int index = 0; index < column_count; ++index) {
            UINT flags = MF_STRING | (m_column_visible[index] ? MF_CHECKED : MF_UNCHECKED);
            if (m_column_visible[index] && visible_count == 1) flags |= MF_GRAYED;
            AppendMenuW(menu, flags, 43000 + index, k_columns[index].title);
        }
        AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        AppendMenuW(menu, MF_STRING, 43100, L"Reset columns");
        const int command = TrackPopupMenu(
            menu,
            TPM_RETURNCMD | TPM_RIGHTBUTTON,
            point.x,
            point.y,
            0,
            m_window,
            nullptr);
        DestroyMenu(menu);
        if (command >= 43000 && command < 43000 + column_count) {
            toggle_column(command - 43000);
        } else if (command == 43100) {
            reset_columns();
        }
    }

    void toggle_column(int column) {
        if (column < 0 || column >= column_count) return;
        int visible_count = 0;
        for (bool visible : m_column_visible) if (visible) ++visible_count;
        if (m_column_visible[column] && visible_count <= 1) return;
        if (m_column_visible[column]) {
            const int width = ListView_GetColumnWidth(m_list, column);
            if (width > 0) m_column_widths[column] = MulDiv(width, 96, static_cast<int>(m_dpi));
            m_column_visible[column] = false;
            ListView_SetColumnWidth(m_list, column, 0);
        } else {
            m_column_visible[column] = true;
            ListView_SetColumnWidth(
                m_list,
                column,
                MulDiv(m_column_widths[column], static_cast<int>(m_dpi), 96));
        }
        save_columns();
    }

    void reset_columns() {
        std::vector<int> order(column_count);
        for (int index = 0; index < column_count; ++index) {
            order[index] = index;
            m_column_visible[index] = k_columns[index].default_visible;
            m_column_widths[index] = k_columns[index].default_width;
            ListView_SetColumnWidth(
                m_list,
                index,
                m_column_visible[index]
                    ? MulDiv(k_columns[index].default_width, static_cast<int>(m_dpi), 96)
                    : 0);
        }
        ListView_SetColumnOrderArray(m_list, column_count, order.data());
        g_cfg_audit_sort_col = column_status;
        g_cfg_audit_sort_dir = 1;
        save_columns();
        refresh_list(true);
    }

    void save_columns() {
        std::vector<int> widths(column_count);
        for (int index = 0; index < column_count; ++index) {
            if (m_column_visible[index]) {
                const int width = ListView_GetColumnWidth(m_list, index);
                if (width > 0) m_column_widths[index] =
                    MulDiv(width, 96, static_cast<int>(m_dpi));
            }
            widths[index] = m_column_widths[index];
        }
        g_cfg_audit_columns = join_int_list(widths).c_str();

        std::vector<int> order(column_count);
        if (!ListView_GetColumnOrderArray(m_list, column_count, order.data())) {
            for (int index = 0; index < column_count; ++index) order[index] = index;
        }
        unsigned visibility_mask = 0;
        for (int index = 0; index < column_count; ++index) {
            if (m_column_visible[index]) visibility_mask |= (1u << index);
        }
        std::ostringstream state;
        state << visibility_mask << "|" << join_int_list(order);
        g_cfg_audit_column_state = state.str().c_str();
    }

    void initialize_result_columns() {
        // Native theme setup can replace the resource ListView. Resolve it
        // after theme hooks and initialize the current control, including
        // its columns, rather than just rebinding rows during a later scan.
        m_list = GetDlgItem(m_window, IDC_AUDIT_RESULTS);
        if (m_list == nullptr || !IsWindow(m_list))
            throw pfc::exception("Audit result ListView is unavailable");
        if (!m_result_provider || m_result_provider->window() != m_list) {
            if (m_result_provider) {
                m_result_provider->detach();
                disconnect_audit_provider(m_result_provider.Get());
            }
            m_result_provider = Microsoft::WRL::Make<AuditResultList>(m_list);
            if (!m_result_provider || !SetWindowSubclass(m_list,
                    audit_result_accessibility_proc, 1,
                    reinterpret_cast<DWORD_PTR>(m_result_provider.Get())))
                throw pfc::exception("Audit result accessibility initialization failed");
            m_result_provider->AddRef(); // Native subclass owns one reference until NCDESTROY.
        }
        ListView_SetExtendedListViewStyleEx(
            m_list,
            LVS_EX_FULLROWSELECT | LVS_EX_DOUBLEBUFFER | LVS_EX_HEADERDRAGDROP | LVS_EX_LABELTIP |
                LVS_EX_INFOTIP,
            LVS_EX_FULLROWSELECT | LVS_EX_DOUBLEBUFFER | LVS_EX_HEADERDRAGDROP | LVS_EX_LABELTIP |
                LVS_EX_INFOTIP);

        const int existing_columns = Header_GetItemCount(ListView_GetHeader(m_list));
        if (existing_columns != 0 && existing_columns != column_count)
            throw pfc::exception("Audit result column schema is incomplete");
        for (int index = existing_columns; index < column_count; ++index) {
            LVCOLUMNW column = {};
            column.mask = LVCF_FMT | LVCF_TEXT | LVCF_WIDTH | LVCF_SUBITEM;
            column.fmt = LVCFMT_LEFT;
            column.iSubItem = index;
            column.pszText = const_cast<wchar_t*>(k_columns[index].title);
            column.cx = ui::scale_for_window_dpi(m_window, k_columns[index].default_width);
            if (ListView_InsertColumn(m_list, index, &column) != index)
                throw pfc::exception("Audit result column creation failed");
        }
        m_tooltips.add_control(
            m_window,
            ListView_GetHeader(m_list),
            L"Click a header to sort. Right-click a header to show or hide columns. "
            L"Physical tag columns show subsong-0 values; Cue columns show only "
            L"unambiguous global Cue values used for exact comparison.");

#if defined(FB2K_ENABLE_TEST_PROBES)
        verify_column_restore_for_test();
#endif
        restore_columns();
    }

    void restore_columns() {
        const pfc::string8 saved_widths = g_cfg_audit_columns.get();
        const std::vector<int> widths = parse_int_list(saved_widths.get_ptr());
        if (widths.size() == column_count) {
            for (int index = 0; index < column_count; ++index) {
                if (widths[index] >= 24 && widths[index] <= 2000) {
                    m_column_widths[index] = widths[index];
                }
            }
        }

        const pfc::string8 saved_state = g_cfg_audit_column_state.get();
        std::string state(saved_state.get_ptr());
        const size_t separator = state.find('|');
        std::vector<int> order;
        if (separator != std::string::npos &&
            state.find('|', separator + 1) == std::string::npos) {
            try {
                const std::string mask_text = state.substr(0, separator);
                size_t consumed = 0;
                const unsigned long parsed_mask = std::stoul(mask_text, &consumed, 10);
                const std::vector<int> parsed_order =
                    parse_int_list(state.substr(separator + 1).c_str());
                bool valid_order = parsed_order.size() == column_count;
                std::vector<bool> seen(column_count, false);
                for (int value : parsed_order) {
                    if (value < 0 || value >= column_count || seen[value]) {
                        valid_order = false;
                        break;
                    }
                    seen[value] = true;
                }
                if (consumed == mask_text.size() &&
                    parsed_mask != 0 &&
                    (parsed_mask >> column_count) == 0 && valid_order) {
                    const unsigned mask = static_cast<unsigned>(parsed_mask);
                    for (int index = 0; index < column_count; ++index) {
                        m_column_visible[index] = (mask & (1u << index)) != 0;
                    }
                    order = parsed_order;
                }
            } catch (...) {
                // Corrupt persisted state must leave the native default columns intact.
            }
        }
        int visible_count = 0;
        for (bool visible : m_column_visible) if (visible) ++visible_count;
        if (visible_count == 0) {
            for (int index = 0; index < column_count; ++index) {
                m_column_visible[index] = k_columns[index].default_visible;
            }
        }

        for (int index = 0; index < column_count; ++index) {
            ListView_SetColumnWidth(
                m_list,
                index,
                m_column_visible[index]
                    ? MulDiv(m_column_widths[index], static_cast<int>(m_dpi), 96)
                    : 0);
        }
        if (order.size() == column_count) {
            std::vector<bool> seen(column_count, false);
            bool valid = true;
            for (int value : order) {
                if (value < 0 || value >= column_count || seen[value]) {
                    valid = false;
                    break;
                }
                seen[value] = true;
            }
            if (valid) {
                const BOOL restored = ListView_SetColumnOrderArray(m_list, column_count, order.data());
#if defined(FB2K_ENABLE_TEST_PROBES)
                if (!restored && g_audit_probe_columns_detail.empty())
                    g_audit_probe_columns_detail = "set_order_failed,header_count=" +
                        std::to_string(Header_GetItemCount(ListView_GetHeader(m_list)));
#else
                (void)restored;
#endif
            }
        }
        update_sort_indicator();
    }

#if defined(FB2K_ENABLE_TEST_PROBES)
    void verify_column_restore_for_test() {
        const pfc::string8 saved_widths = g_cfg_audit_columns.get();
        const pfc::string8 saved_state = g_cfg_audit_column_state.get();
        const auto reset_native = [&] {
            std::vector<int> order(column_count);
            for (int index = 0; index < column_count; ++index) {
                order[index] = index;
                m_column_visible[index] = k_columns[index].default_visible;
                m_column_widths[index] = k_columns[index].default_width;
            }
            ListView_SetColumnOrderArray(m_list, column_count, order.data());
        };
        bool passed = true;
        int scenario = 0;
        g_audit_probe_columns_detail.clear();
        std::vector<int> reverse_order;
        std::vector<int> widths(column_count, 177);
        for (int index = column_count - 1; index >= 0; --index)
            reverse_order.push_back(index);
        const std::string order_text = join_int_list(reverse_order);
        const std::string width_text = join_int_list(widths);
        const auto check = [&](const std::string& state, bool valid) {
            ++scenario;
            reset_native();
            g_cfg_audit_columns = width_text.c_str();
            g_cfg_audit_column_state = state.c_str();
            restore_columns(); // Same cfg-backed implementation as normal startup.
            std::vector<int> actual_order(column_count);
            passed = ListView_GetColumnOrderArray(
                m_list, column_count, actual_order.data()) != FALSE && passed;
            for (int index = 0; index < column_count; ++index) {
                const bool visible = valid ? index == column_file
                                           : k_columns[index].default_visible;
                const int expected_width = visible
                    ? MulDiv(177, static_cast<int>(m_dpi), 96) : 0;
                passed = passed && ListView_GetColumnWidth(m_list, index) == expected_width;
                const int expected_order = valid ? column_count - 1 - index : index;
                passed = passed && actual_order[index] == expected_order;
                if ((ListView_GetColumnWidth(m_list, index) != expected_width ||
                     actual_order[index] != expected_order) && g_audit_probe_columns_detail.empty()) {
                    g_audit_probe_columns_detail = "header_count=" + std::to_string(Header_GetItemCount(ListView_GetHeader(m_list))) + ",case=" + std::to_string(scenario) +
                        ",column=" + std::to_string(index) + ",width=" +
                        std::to_string(ListView_GetColumnWidth(m_list, index)) +
                        ",expected_width=" + std::to_string(expected_width) + ",order=" +
                        std::to_string(actual_order[index]) + ",expected_order=" + std::to_string(expected_order);
                }
            }
        };
        check("2|" + order_text, true);
        check("2junk|" + order_text, false);
        check("2|" + order_text + "junk", false);
        check("0|" + order_text, false);
        check("65536|" + order_text, false);
        check("2|0,0,2,3,4,5,6,7,8,9,10,11,12,13,14", false);
        check("2|" + order_text + "|0", false);
        // Width parsing must also reject a partial final integer.
        reset_native();
        g_cfg_audit_column_state = "";
        g_cfg_audit_columns = (width_text + "junk").c_str();
        restore_columns();
        for (int index = 0; index < column_count; ++index) {
            const int expected_width = k_columns[index].default_visible
                ? MulDiv(k_columns[index].default_width, static_cast<int>(m_dpi), 96) : 0;
            const int actual_width = ListView_GetColumnWidth(m_list, index);
            passed = passed && actual_width == expected_width;
            if (actual_width != expected_width && g_audit_probe_columns_detail.empty()) {
                g_audit_probe_columns_detail = "case=invalid-width,column=" + std::to_string(index) +
                    ",width=" + std::to_string(actual_width) + ",expected_width=" + std::to_string(expected_width);
            }
        }
        g_cfg_audit_columns = saved_widths.get_ptr();
        g_cfg_audit_column_state = saved_state.get_ptr();
        reset_native();
        g_audit_probe_columns_pass.store(passed);
    }
#endif

    void setup_filter() {
        constexpr const wchar_t* filters[] = {
            L"Problems",
            L"All",
            L"Empty",
            L"Incomplete",
            L"Mismatch",
            L"Review",
            L"OK",
        };
        for (const auto* filter : filters) {
            SendDlgItemMessageW(
                m_window, IDC_AUDIT_FILTER, CB_ADDSTRING, 0,
                reinterpret_cast<LPARAM>(filter));
        }
        const int selected = audit_valid_filter(g_cfg_audit_filter);
        SendDlgItemMessageW(m_window, IDC_AUDIT_FILTER, CB_SETCURSEL, selected, 0);
    }

    void refresh_list(bool preserve_selection) {
        // foobar's native theme/layout initialization may recreate the
        // ListView after WM_INITDIALOG. Never keep writing into a stale HWND.
        const HWND current_list = GetDlgItem(m_window, IDC_AUDIT_RESULTS);
        if (current_list == nullptr || !IsWindow(current_list)) {
            throw pfc::exception("Audit result ListView is unavailable");
        }
        if (m_list != current_list) {
            initialize_result_columns();
        }
        std::set<std::string> selected_paths;
        if (preserve_selection) {
            std::vector<size_t> selected;
            if (snapshot_selected_models(selected))
                for (const size_t index : selected) selected_paths.insert(m_rows[index].path);
        }

        std::vector<size_t> visible;
        visible.reserve(m_rows.size());
        const int filter = audit_valid_filter(g_cfg_audit_filter);
        for (size_t index = 0; index < m_rows.size(); ++index) {
            if (filter_matches(m_rows[index], filter)) visible.push_back(index);
        }

        const int sort_column = audit_valid_sort_column(g_cfg_audit_sort_col);
        const int sort_direction = g_cfg_audit_sort_dir < 0 ? -1 : 1;
        std::stable_sort(
            visible.begin(),
            visible.end(),
            [this, sort_column, sort_direction](size_t left, size_t right) {
                const int result = compare_rows(m_rows[left], m_rows[right], sort_column);
                return sort_direction > 0 ? result < 0 : result > 0;
            });

        // ListView sends synchronous LVN_ITEMCHANGED while rows are replaced.
        // Updating selection-dependent buttons from inside that notification
        // re-enters the same control. Defer the single update until the batch
        // finishes, including during exceptions.
        struct refresh_scope {
            bool& active;
            explicit refresh_scope(bool& target) : active(target) { active = true; }
            ~refresh_scope() { active = false; }
        } rebuilding(m_refreshing_list);

        SendMessageW(m_list, WM_SETREDRAW, FALSE, 0);
        // Invalidate retained UIA row objects before native indices are reused.
        // A filtered, sorted or replaced row can never select a different file.
        m_result_provider->invalidate();
        ListView_DeleteAllItems(m_list);
        for (size_t display_index = 0; display_index < visible.size(); ++display_index) {
            const size_t row_index = visible[display_index];
            const auto& row = m_rows[row_index];
            pfc::stringcvt::string_wide_from_utf8 status(physical_audit_status_name(row.status));
            LVITEMW item = {};
            item.mask = LVIF_TEXT | LVIF_PARAM;
            item.iItem = static_cast<int>(display_index);
            item.iSubItem = 0;
            item.pszText = const_cast<wchar_t*>(static_cast<const wchar_t*>(status));
            item.lParam = static_cast<LPARAM>(row_index);
            SetLastError(ERROR_SUCCESS);
            const int inserted = ListView_InsertItem(m_list, &item);
#if defined(FB2K_ENABLE_TEST_PROBES)
            g_audit_probe_insert_result.store(inserted);
            g_audit_probe_insert_error.store(static_cast<int>(GetLastError()));
            g_audit_probe_list_style.store(static_cast<int>(GetWindowLongPtrW(m_list, GWL_STYLE)));
            g_audit_probe_list_unicode.store(ListView_GetUnicodeFormat(m_list));
            const HWND resolved = GetDlgItem(m_window, IDC_AUDIT_RESULTS);
            g_audit_probe_cached_valid.store(IsWindow(m_list) != FALSE);
            g_audit_probe_resolved_valid.store(IsWindow(resolved) != FALSE);
            g_audit_probe_handles_equal.store(resolved == m_list);
            g_audit_probe_actual_rows.store(
                IsWindow(resolved) ? ListView_GetItemCount(resolved) : -1);
#endif
            if (inserted < 0) continue;

            pfc::stringcvt::string_wide_from_utf8 accessible_name(row_tooltip_text(row).c_str());
            m_result_provider->append(item.lParam, accessible_name);

            const std::string values[] = {
                physical_audit_status_name(row.status),
                row.file_name,
                row.folder,
                row.format,
                row.artist,
                row.album_artist,
                row.album,
                row.date,
                row.genre,
                row.cue_artist,
                row.cue_album,
                row.cue_date,
                row.cue_genre,
                row.missing_fields,
                cue_comparison_text(row),
            };
            for (int column = 1; column < column_count; ++column) {
                pfc::stringcvt::string_wide_from_utf8 wide(values[column].c_str());
                ListView_SetItemText(
                    m_list, inserted, column,
                    const_cast<wchar_t*>(static_cast<const wchar_t*>(wide)));
            }
            if (selected_paths.count(row.path) != 0) {
                ListView_SetItemState(
                    m_list, inserted, LVIS_SELECTED, LVIS_SELECTED);
            }
        }
        SendMessageW(m_list, WM_SETREDRAW, TRUE, 0);
        InvalidateRect(m_list, nullptr, TRUE);
        update_sort_indicator();
        update_edit_enabled();
        m_result_provider->publish();
#if defined(FB2K_ENABLE_TEST_PROBES)
        g_audit_probe_model_rows.store(m_rows.size());
        g_audit_probe_filtered_rows.store(visible.size());
        g_audit_probe_native_rows.store(ListView_GetItemCount(m_list));
        g_audit_probe_filter.store(filter);
        g_audit_probe_list_visible.store(IsWindowVisible(m_list) != FALSE);
#endif
    }

    void update_sort_indicator() {
        const HWND header = ListView_GetHeader(m_list);
        if (header == nullptr) return;
        const int sort_column = audit_valid_sort_column(g_cfg_audit_sort_col);
        const bool ascending = g_cfg_audit_sort_dir >= 0;
        for (int index = 0; index < column_count; ++index) {
            HDITEMW item = {};
            item.mask = HDI_FORMAT;
            if (!Header_GetItem(header, index, &item)) continue;
            item.fmt &= ~(HDF_SORTUP | HDF_SORTDOWN);
            if (index == sort_column) item.fmt |= ascending ? HDF_SORTUP : HDF_SORTDOWN;
            Header_SetItem(header, index, &item);
        }
    }

    void layout() {
        if (m_window == nullptr) return;
        RECT client = {};
        GetClientRect(m_window, &client);
        const int margin = ui::scale_for_window_dpi(m_window, 8);
        const int gap = ui::scale_for_window_dpi(m_window, 6);
        const int top_height = ui::scale_for_window_dpi(m_window, 24);
        const int progress_height = ui::scale_for_window_dpi(m_window, 8);
        const int progress_gap = ui::scale_for_window_dpi(m_window, 3);
        const int filter_label_width = ui::scale_for_window_dpi(m_window, 36);
        const int filter_width = ui::scale_for_window_dpi(m_window, 160);
        const int bottom_height = ui::scale_for_window_dpi(m_window, 30);
        const int detail_height = ui::scale_for_window_dpi(m_window, 24);
        const int detail_label_width = ui::scale_for_window_dpi(m_window, 104);
        const int button_height = ui::scale_for_window_dpi(m_window, 26);

        const int right = client.right - margin;
        const int filter_left = right - filter_width;
        const int label_left = filter_left - gap - filter_label_width;
        MoveWindow(
            GetDlgItem(m_window, IDC_AUDIT_STATUS),
            margin, margin,
            std::max<int>(20, label_left - margin - gap), top_height,
            TRUE);
        MoveWindow(
            GetDlgItem(m_window, IDC_AUDIT_FILTER_LABEL),
            label_left, margin + ui::scale_for_window_dpi(m_window, 3),
            filter_label_width, top_height, TRUE);
        MoveWindow(
            GetDlgItem(m_window, IDC_AUDIT_FILTER),
            filter_left, margin,
            filter_width, ui::scale_for_window_dpi(m_window, 180), TRUE);

        const int progress_top = margin + top_height + progress_gap;
        MoveWindow(
            m_progress,
            margin, progress_top,
            std::max<int>(40, client.right - 2 * margin),
            progress_height,
            TRUE);

        const int list_top = progress_top + progress_height + gap;
        const int list_bottom = client.bottom - margin - bottom_height - gap - detail_height - gap;
        MoveWindow(
            m_list,
            margin, list_top,
            std::max<int>(40, client.right - 2 * margin),
            std::max<int>(40, list_bottom - list_top),
            TRUE);
        const int detail_top = list_bottom + gap;
        MoveWindow(
            GetDlgItem(m_window, IDC_AUDIT_RESULT_DETAIL_LABEL),
            margin, detail_top + ui::scale_for_window_dpi(m_window, 3),
            detail_label_width, detail_height, TRUE);
        MoveWindow(
            m_accessible_detail,
            margin + detail_label_width + gap, detail_top,
            std::max<int>(40, client.right - 2 * margin - detail_label_width - gap),
            detail_height, TRUE);

        int x = margin;
        struct button_layout { int id; int width; };
        const button_layout buttons[] = {
            {IDC_AUDIT_RESCAN, 72},
            {IDC_AUDIT_CANCEL, 88},
            {IDC_AUDIT_EDIT_PHYSICAL, 166},
            {IDC_AUDIT_RESET_COLUMNS, 104},
        };
        const int y = client.bottom - margin - button_height;
        for (const auto& button : buttons) {
            const int width = ui::scale_for_window_dpi(m_window, button.width);
            MoveWindow(GetDlgItem(m_window, button.id), x, y, width, button_height, TRUE);
            x += width + gap;
        }
        const int close_width = ui::scale_for_window_dpi(m_window, 72);
        MoveWindow(
            GetDlgItem(m_window, IDC_AUDIT_CLOSE),
            client.right - margin - close_width, y,
            close_width, button_height, TRUE);
    }

    void restore_geometry() {
        // (-1,-1) is the *pair* used by the untouched preference defaults.
        // Negative coordinates individually are valid for secondary monitors
        // placed left of or above the primary display.
        const std::int64_t raw_x = g_cfg_audit_win_x;
        const std::int64_t raw_y = g_cfg_audit_win_y;
        if (!audit_has_saved_position(raw_x, raw_y)) return;

        // cfg_int persists 64-bit values; Win32 RECT/MulDiv consume 32-bit
        // coordinates. Bound corrupted preferences before narrowing/scaling.
        const auto bounded_position = [](std::int64_t position) {
            return static_cast<int>(std::clamp<std::int64_t>(
                position, std::numeric_limits<int>::min() / 2,
                std::numeric_limits<int>::max() / 2));
        };
        const int saved_x = bounded_position(raw_x);
        const int saved_y = bounded_position(raw_y);
        const int saved_width = static_cast<int>(std::clamp<std::int64_t>(
            g_cfg_audit_win_w, 760, 32768));
        const int saved_height = static_cast<int>(std::clamp<std::int64_t>(
            g_cfg_audit_win_h, 440, 32768));
        int width = MulDiv(saved_width, static_cast<int>(m_dpi), 96);
        int height = MulDiv(saved_height, static_cast<int>(m_dpi), 96);
        RECT desired = {saved_x, saved_y, saved_x + width, saved_y + height};
        HMONITOR monitor = MonitorFromRect(&desired, MONITOR_DEFAULTTONEAREST);
        MONITORINFO info = {sizeof(info)};
        if (!GetMonitorInfoW(monitor, &info)) return;
        const RECT work = info.rcWork;
        width = std::min<int>(width, work.right - work.left);
        height = std::min<int>(height, work.bottom - work.top);
        int x = std::clamp<int>(saved_x, work.left, std::max<int>(work.left, work.right - width));
        int y = std::clamp<int>(saved_y, work.top, std::max<int>(work.top, work.bottom - height));
        SetWindowPos(
            m_window, nullptr, x, y, width, height,
            SWP_NOZORDER | SWP_NOACTIVATE);
    }

    void save_geometry() {
        WINDOWPLACEMENT placement = {sizeof(placement)};
        if (!GetWindowPlacement(m_window, &placement)) return;
        const RECT normal = placement.rcNormalPosition;
        g_cfg_audit_win_x = normal.left;
        g_cfg_audit_win_y = normal.top;
        const UINT dpi = m_dpi == 0 ? 96 : m_dpi;
        g_cfg_audit_win_w = MulDiv(normal.right - normal.left, 96, static_cast<int>(dpi));
        g_cfg_audit_win_h = MulDiv(normal.bottom - normal.top, 96, static_cast<int>(dpi));
        g_cfg_audit_win_max = placement.showCmd == SW_SHOWMAXIMIZED;
    }

    void save_state() {
        save_geometry();
        save_columns();
    }

    void on_dpi_changed(UINT new_dpi, const RECT* suggested) {
        if (new_dpi == 0) new_dpi = 96;
        const UINT old_dpi = m_dpi == 0 ? 96 : m_dpi;
        for (int index = 0; index < column_count; ++index) {
            if (m_column_visible[index]) {
                const int width = ListView_GetColumnWidth(m_list, index);
                if (width > 0) {
                    ListView_SetColumnWidth(
                        m_list, index,
                        ui::scale_between_dpi(width, old_dpi, new_dpi));
                }
            }
        }
        m_dpi = new_dpi;
        m_tooltips.update_dpi(m_window);
        if (suggested != nullptr) {
            SetWindowPos(
                m_window, nullptr,
                suggested->left, suggested->top,
                suggested->right - suggested->left,
                suggested->bottom - suggested->top,
                SWP_NOZORDER | SWP_NOACTIVATE);
        }
        layout();
    }

    LRESULT handle_notify(NMHDR* header) {
        if (header == nullptr) return 0;
        if (header->hwndFrom == m_list) {
            switch (header->code) {
            case LVN_COLUMNCLICK: {
                const auto* info = reinterpret_cast<NMLISTVIEW*>(header);
                on_column_click(info->iSubItem);
                return 0;
            }
            case NM_DBLCLK:
                edit_selected_physical();
                return 0;
            case LVN_ITEMCHANGED:
                if (!m_refreshing_list) {
#if defined(FB2K_ENABLE_TEST_PROBES)
                    // Change native eligibility or enter the real sort/rebuild
                    // during the UIA call's original LVN_ITEMCHANGED callback.
                    // Restricted to the disposable two-file/48-file tests.
                    const auto* change = reinterpret_cast<NMLISTVIEW*>(header);
                    const bool deselected = (change->uOldState & LVIS_SELECTED) &&
                        !(change->uNewState & LVIS_SELECTED);
                    const bool selected = (change->uNewState & LVIS_SELECTED) &&
                        !(change->uOldState & LVIS_SELECTED);
                    const bool focused = (change->uNewState & LVIS_FOCUSED) &&
                        !(change->uOldState & LVIS_FOCUSED);
                    if ((m_test_action_reentry == 1 && deselected) ||
                        (m_test_action_reentry == 2 && focused) ||
                        (m_test_action_reentry == 5 && selected)) {
                        m_test_action_reentry = 0;
                        on_column_click(audit_valid_sort_column(g_cfg_audit_sort_col));
                        return 0;
                    }
                    if ((m_test_action_reentry == 6 && selected) ||
                        (m_test_action_reentry == 7 && deselected) ||
                        (m_test_action_reentry == 8 && selected) ||
                        (m_test_action_reentry == 9 && deselected)) {
                        const int mode = m_test_action_reentry;
                        m_test_action_reentry = 0;
                        ListView_SetItemState(m_list, -1, 0, LVIS_SELECTED);
                        if (mode != 9)
                            ListView_SetItemState(m_list, ListView_GetItemCount(m_list) - 1,
                                LVIS_SELECTED, LVIS_SELECTED);
                        return 0;
                    }
                    if (m_test_action_reentry == 12 && selected) {
                        m_test_action_reentry = 0;
                        m_test_bulk_commands_probed = true;
                        edit_selected_physical();
                        copy_selected();
                    }
                    if (focused && (m_test_action_reentry == 10 || m_test_action_reentry == 11)) {
                        const int mode = m_test_action_reentry;
                        m_test_action_reentry = 0;
                        if (mode == 10) {
                            ListView_SetItemState(m_list, ListView_GetItemCount(m_list) - 1,
                                LVIS_FOCUSED, LVIS_FOCUSED);
                        } else {
                            ::SetFocus(m_accessible_detail);
                        }
                        return 0;
                    }
                    if (deselected && (m_test_action_reentry == 3 || m_test_action_reentry == 4)) {
                        const int mode = m_test_action_reentry;
                        m_test_action_reentry = 0;
                        if (mode == 3) ShowWindow(m_list, SW_HIDE);
                        else EnableWindow(m_list, FALSE);
                    }
#endif
                    if (!m_result_provider || !m_result_provider->bulk_selection()) update_edit_enabled();
                    if (m_result_provider)
                        m_result_provider->selection_changed(*reinterpret_cast<NMLISTVIEW*>(header));
                }
                return 0;
            case LVN_GETINFOTIPW: {
                auto* tip = reinterpret_cast<NMLVGETINFOTIPW*>(header);
                if (tip->iItem < 0 || tip->pszText == nullptr || tip->cchTextMax <= 0) return 0;
                tip->pszText[0] = 0;
                const auto provider = m_result_provider;
                if (!provider || !provider->available() || provider->window() != m_list ||
                    static_cast<size_t>(tip->iItem) >= provider->items().size()) return 0;
                const auto generation = provider->generation();
                LVITEMW entry = {};
                entry.mask = LVIF_PARAM;
                entry.iItem = tip->iItem;
                if (!ListView_GetItem(m_list, &entry)) return 0;
                if (!provider->available() || provider->generation() != generation ||
                    static_cast<size_t>(tip->iItem) >= provider->items().size() ||
                    provider->items()[static_cast<size_t>(tip->iItem)].model != entry.lParam) return 0;
                const std::wstring name = provider->items()[static_cast<size_t>(tip->iItem)].name;
                wcsncpy_s(
                    tip->pszText,
                    static_cast<size_t>(tip->cchTextMax),
                    name.c_str(),
                    _TRUNCATE);
                return 0;
            }
            case LVN_KEYDOWN: {
                if (!result_input_available()) return 0;
                const auto* key = reinterpret_cast<NMLVKEYDOWN*>(header);
                if (key->wVKey == VK_RETURN) {
                    edit_selected_physical();
                } else if (key->wVKey == 'A' && (GetKeyState(VK_CONTROL) & 0x8000) != 0) {
                    select_all();
                } else if (key->wVKey == 'C' && (GetKeyState(VK_CONTROL) & 0x8000) != 0) {
                    copy_selected();
                }
                return 0;
            }
            }
        }
        if (header->hwndFrom == ListView_GetHeader(m_list)) {
            if (header->code == NM_RCLICK) {
                POINT point = {};
                GetCursorPos(&point);
                show_column_menu(point);
                return 0;
            }
            if (header->code == HDN_ENDTRACKW || header->code == HDN_ENDTRACKA ||
                header->code == HDN_ENDDRAG) {
                save_columns();
            }
        }
        return 0;
    }

    static INT_PTR CALLBACK dialog_proc(HWND window, UINT message, WPARAM w_param, LPARAM l_param) {
        audit_window* self = reinterpret_cast<audit_window*>(
            GetWindowLongPtrW(window, DWLP_USER));
        if (message == WM_INITDIALOG) {
            self = reinterpret_cast<audit_window*>(l_param);
            SetWindowLongPtrW(window, DWLP_USER, reinterpret_cast<LONG_PTR>(self));
            g_audit_window = window;
            return self->on_init(window);
        }
        if (self == nullptr) return FALSE;

        switch (message) {
        case WM_COMMAND:
            switch (LOWORD(w_param)) {
            case IDC_AUDIT_FILTER:
                if (HIWORD(w_param) == CBN_SELCHANGE) self->on_filter_changed();
                return TRUE;
            case IDC_AUDIT_ACCESSIBLE_DETAIL:
                // The hosted ListView may not send every selection-change
                // notification reliably. Refresh the live selected row when
                // keyboard/screenreader focus enters the read-only detail.
                if (HIWORD(w_param) == EN_SETFOCUS) self->update_edit_enabled();
                return TRUE;
            case IDC_AUDIT_RESCAN:
                self->on_start_scan();
                return TRUE;
            case IDC_AUDIT_CANCEL:
                self->cancel_scan();
                return TRUE;
            case IDC_AUDIT_EDIT_PHYSICAL:
                self->edit_selected_physical();
                return TRUE;
            case IDC_AUDIT_RESET_COLUMNS:
                self->reset_columns();
                return TRUE;
            case IDC_AUDIT_CLOSE:
            case IDCANCEL:
                self->close();
                return TRUE;
            }
            break;
        case WM_NOTIFY:
            self->handle_notify(reinterpret_cast<NMHDR*>(l_param));
            return TRUE;
        case WM_SIZE:
            self->layout();
            return TRUE;
        case WM_GETMINMAXINFO: {
            auto* info = reinterpret_cast<MINMAXINFO*>(l_param);
            info->ptMinTrackSize.x = ui::scale_for_window_dpi(window, 760);
            info->ptMinTrackSize.y = ui::scale_for_window_dpi(window, 440);
            return TRUE;
        }
        case WM_DPICHANGED:
            self->on_dpi_changed(
                HIWORD(w_param),
                reinterpret_cast<const RECT*>(l_param));
            return TRUE;
        case WM_CLOSE:
            self->close();
            return TRUE;
#if defined(FB2K_ENABLE_TEST_PROBES)
        case WM_AUDIT_TEST_HIT_TEST: {
            // Exercise the real HWND-bound fragment root, including points
            // outside it that the global UIA desktop router would intercept.
            const auto probe = [&]() -> LRESULT {
                wchar_t actions[8] = {}, runner_temp[2] = {};
                if (GetEnvironmentVariableW(L"GITHUB_ACTIONS", actions, 8) != 4 ||
                    wcscmp(actions, L"true") != 0 ||
                    GetEnvironmentVariableW(L"RUNNER_TEMP", runner_temp, 2) == 0 ||
                    self->m_scan || !self->m_result_provider ||
                    (self->m_rows.size() != 2 && self->m_rows.size() != 48))
                    return E_ACCESSDENIED;
                Microsoft::WRL::ComPtr<IRawElementProviderFragment> hit;
                HRESULT hr = self->m_result_provider->ElementProviderFromPoint(
                    static_cast<LONG>(w_param), static_cast<LONG>(l_param), &hit);
                if (FAILED(hr)) return hr;
                if (!hit) return 0;
                SAFEARRAY* identity = nullptr;
                hr = hit->GetRuntimeId(&identity);
                if (FAILED(hr)) return hr;
                // A fixed positive wire code avoids pointer-width extension
                // of a negative LRESULT across Win32 host / x64 observer.
                if (!identity) return 0x10000; // Root, distinct from rows 1..48.
                LONG lower = 0, upper = 0, index = -1;
                if (SafeArrayGetDim(identity) != 1 ||
                    FAILED(SafeArrayGetLBound(identity, 1, &lower)) ||
                    FAILED(SafeArrayGetUBound(identity, 1, &upper)) ||
                    upper - lower != 5)
                    hr = E_UNEXPECTED;
                else hr = SafeArrayGetElement(identity, &upper, &index);
                SafeArrayDestroy(identity);
                if (FAILED(hr)) return hr;
                return index >= 0 ? static_cast<LRESULT>(index) + 1 : E_UNEXPECTED;
            };
            SetWindowLongPtrW(window, DWLP_MSGRESULT, probe());
            return TRUE;
        }
        case WM_AUDIT_TEST_PHYSICAL_EDITOR: {
            const auto probe = [&]() -> LRESULT {
                wchar_t actions[8] = {}, runner_temp[2] = {};
                if (GetEnvironmentVariableW(L"GITHUB_ACTIONS", actions, 8) != 4 ||
                    wcscmp(actions, L"true") != 0 ||
                    GetEnvironmentVariableW(L"RUNNER_TEMP", runner_temp, 2) == 0 ||
                    self->m_scan || self->m_rows.size() != 2 || w_param > 9)
                    return 0x10000;
                if (w_param == 0) return self->m_test_physical_editor_dispatches;
                if (w_param == 1) return static_cast<LRESULT>(self->m_test_physical_editor_targets);
                if (w_param == 2) return static_cast<LRESULT>(self->m_test_physical_editor_virtual_targets);
                if (w_param == 6) {
                    // Query the actual fragment and property provider, rather
                    // than the managed HWND proxy's fallback visibility.
                    if (!self->m_result_provider) return 0x10000;
                    UiaRect bounds = {};
                    VARIANT offscreen = {}, rectangle = {};
                    const HRESULT geometry = self->m_result_provider->get_BoundingRectangle(&bounds);
                    const HRESULT property = self->m_result_provider->GetPropertyValue(
                        UIA_IsOffscreenPropertyId, &offscreen);
                    const HRESULT rect_property = self->m_result_provider->GetPropertyValue(
                        UIA_BoundingRectanglePropertyId, &rectangle);
                    LONG lower = -1, upper = -1;
                    bool valid = SUCCEEDED(geometry) && SUCCEEDED(property) &&
                        offscreen.vt == VT_BOOL && SUCCEEDED(rect_property) &&
                        rectangle.vt == (VT_ARRAY | VT_R8) && rectangle.parray &&
                        SafeArrayGetDim(rectangle.parray) == 1 &&
                        SUCCEEDED(SafeArrayGetLBound(rectangle.parray, 1, &lower)) &&
                        SUCCEEDED(SafeArrayGetUBound(rectangle.parray, 1, &upper)) &&
                        lower == 0 && upper == 3 &&
                        ((bounds.width > 0 && bounds.height > 0) ||
                         (bounds.width == 0 && bounds.height == 0));
                    const double expected[] = {bounds.left, bounds.top, bounds.width, bounds.height};
                    for (LONG index = 0; valid && index < 4; ++index) {
                        double value = 0;
                        valid = SUCCEEDED(SafeArrayGetElement(rectangle.parray, &index, &value)) &&
                            value == expected[index];
                    }
                    const LRESULT state = (offscreen.boolVal == VARIANT_TRUE ? 1 : 0) |
                        (bounds.width == 0 && bounds.height == 0 ? 2 : 0);
                    VariantClear(&rectangle);
                    VariantClear(&offscreen);
                    return valid ? state : 0x10000;
                }
                if (w_param == 5) {
                    // Query the actual production COM selection, including its
                    // failure out-parameter contract; no test-side mock rows.
                    if (!self->m_result_provider) return 0x10000;
                    SAFEARRAY* selection = nullptr;
                    const HRESULT hr = self->m_result_provider->GetSelection(&selection);
                    if (FAILED(hr)) {
                        if (selection) { SafeArrayDestroy(selection); return 0x10000; }
                        return hr == UIA_E_ELEMENTNOTAVAILABLE ? 0x10001 : 0x10000;
                    }
                    LONG lower = 0, upper = -1;
                    VARTYPE type = VT_EMPTY;
                    const bool valid = selection && SafeArrayGetDim(selection) == 1 &&
                        SUCCEEDED(SafeArrayGetVartype(selection, &type)) && type == VT_UNKNOWN &&
                        SUCCEEDED(SafeArrayGetLBound(selection, 1, &lower)) &&
                        SUCCEEDED(SafeArrayGetUBound(selection, 1, &upper));
                    if (selection) SafeArrayDestroy(selection);
                    const LONG count = upper - lower + 1;
                    return valid && count >= 0 && count <= 2 ? count : 0x10000;
                }
                if (w_param == 9) {
                    if (l_param < 0 || l_param > 1 || !self->m_result_provider ||
                        self->m_result_provider->items().size() != 2) return 0x10000;
                    wchar_t text[2048] = {};
                    NMLVGETINFOTIPW tip = {};
                    tip.hdr.hwndFrom = self->m_list;
                    tip.hdr.idFrom = IDC_AUDIT_RESULTS;
                    tip.hdr.code = LVN_GETINFOTIPW;
                    tip.iItem = static_cast<int>(l_param);
                    tip.pszText = text;
                    tip.cchTextMax = 2048;
                    SendMessageW(window, WM_NOTIFY, IDC_AUDIT_RESULTS, reinterpret_cast<LPARAM>(&tip));
                    if (!text[0]) return 0;
                    return self->m_result_provider->items()[static_cast<size_t>(l_param)].name == text ? 1 : 0x10000;
                }
                if (w_param == 8) {
                    self->copy_selected(); // Same production handler as native Ctrl+C.
                    return 1;
                }
                if (l_param < 0 || l_param > 1 || !self->m_result_provider ||
                    self->m_result_provider->items().size() != 2) return 0x10000;
                LVITEMW item = {};
                item.mask = LVIF_PARAM;
                item.iItem = static_cast<int>(l_param);
                // Corrupt/restore only the native test row's model key. The
                // real editor must reject the entire mixed valid/invalid set.
                item.lParam = w_param == 3 ? static_cast<LPARAM>(self->m_rows.size()) :
                    self->m_result_provider->items()[static_cast<size_t>(
                        w_param == 7 ? 1 - l_param : l_param)].model;
                return ListView_SetItem(self->m_list, &item) ? 1 : 0x10000;
            };
            SetWindowLongPtrW(window, DWLP_MSGRESULT, probe());
            return TRUE;
        }
        case WM_AUDIT_TEST_PROVIDER_ACTION: {
            // Call the actual live COM provider without UIA's outer HWND
            // activation routing, so native no-effect checks can isolate it.
            const auto probe = [&]() -> LRESULT {
                wchar_t actions[8] = {}, runner_temp[2] = {};
                if (GetEnvironmentVariableW(L"GITHUB_ACTIONS", actions, 8) != 4 ||
                    wcscmp(actions, L"true") != 0 ||
                    GetEnvironmentVariableW(L"RUNNER_TEMP", runner_temp, 2) == 0 ||
                    self->m_scan || self->m_rows.size() != 2 ||
                    !self->m_result_provider || w_param > 6 || l_param < 0 || l_param > 1)
                    return 4;
                auto provider = self->m_result_provider;
                if (w_param == 6) return static_cast<LRESULT>(provider->test_focus_requests());
                HRESULT hr = E_UNEXPECTED;
                if (w_param == 0) hr = provider->SetFocus();
                else {
                    Microsoft::WRL::ComPtr<IRawElementProviderFragment> row;
                    hr = provider->row(static_cast<int>(l_param), &row);
                    if (SUCCEEDED(hr) && !row) hr = UIA_E_ELEMENTNOTAVAILABLE;
                    if (SUCCEEDED(hr)) {
                        if (w_param == 4) hr = row->SetFocus();
                        else if (w_param == 5) {
                            Microsoft::WRL::ComPtr<IScrollItemProvider> scroll;
                            hr = row.As(&scroll);
                            if (SUCCEEDED(hr)) hr = scroll->ScrollIntoView();
                        } else {
                            Microsoft::WRL::ComPtr<ISelectionItemProvider> selection;
                            hr = row.As(&selection);
                            if (SUCCEEDED(hr)) {
                                if (w_param == 1) hr = selection->Select();
                                else if (w_param == 2) hr = selection->AddToSelection();
                                else hr = selection->RemoveFromSelection();
                            }
                        }
                    }
                }
                // Positive wire values are invariant across Win32/x64.
                if (hr == S_OK) return 0;
                if (hr == UIA_E_INVALIDOPERATION) return 1;
                if (hr == UIA_E_ELEMENTNOTENABLED) return 2;
                if (hr == UIA_E_ELEMENTNOTAVAILABLE) return 3;
                return 4;
            };
            SetWindowLongPtrW(window, DWLP_MSGRESULT, probe());
            return TRUE;
        }
        case WM_AUDIT_TEST_SCAN: {
            wchar_t actions[8] = {}, runner_temp[2] = {};
            if (GetEnvironmentVariableW(L"GITHUB_ACTIONS", actions, 8) != 4 ||
                wcscmp(actions, L"true") != 0 ||
                GetEnvironmentVariableW(L"RUNNER_TEMP", runner_temp, 2) == 0 ||
                self->m_scope != audit_scope::selection ||
                self->m_seed.get_count() == 0 || self->m_seed.get_count() > 2 || w_param > 5) {
                SetWindowLongPtrW(window, DWLP_MSGRESULT, 0);
                return TRUE;
            }
            LRESULT result = 0;
            if (w_param == 0)
                result = static_cast<LRESULT>(static_cast<std::uint32_t>(self->m_last_scan_token) + 1);
            else if (w_param == 1)
                result = static_cast<LRESULT>(static_cast<std::uint32_t>(self->m_last_scan_token >> 32) + 1);
            else if (w_param == 2 && !self->m_scan) {
                self->m_test_hold_scan_completion = true;
                self->m_test_scan_completions_held = 0;
                result = 1;
            } else if (w_param == 3 && self->m_scan)
                result = self->m_test_scan_completions_held;
            else if (w_param == 4)
                result = static_cast<LRESULT>(self->m_test_scan_progress_accepted + 1);
            else if (w_param == 5 && self->m_scan &&
                     self->m_scan->completed.load(std::memory_order_acquire)) {
                self->m_test_hold_scan_completion = false;
                post_scan_message(window, WM_AUDIT_DONE, self->m_scan->token);
                result = 1;
            }
            SetWindowLongPtrW(window, DWLP_MSGRESULT, result);
            return TRUE;
        }
        case WM_AUDIT_TEST_DETACH: {
            wchar_t actions[8] = {}, runner_temp[2] = {};
            if (GetEnvironmentVariableW(L"GITHUB_ACTIONS", actions, 8) == 4 &&
                wcscmp(actions, L"true") == 0 &&
                GetEnvironmentVariableW(L"RUNNER_TEMP", runner_temp, 2) > 0 &&
                !self->m_scan && self->m_result_provider &&
                (self->m_rows.size() == 1 || self->m_rows.size() == 2) &&
                (w_param == 0 || w_param == 1)) {
                const LRESULT value = w_param == 0 ?
                    static_cast<LRESULT>(g_audit_detach_checks.load() + 1) :
                    (g_audit_detach_pass.load() ? 1 : 0);
                SetWindowLongPtrW(window, DWLP_MSGRESULT, value);
                return TRUE;
            }
            SetWindowLongPtrW(window, DWLP_MSGRESULT, 0);
            return TRUE;
        }
        case WM_AUDIT_TEST_ACTION_REENTRY: {
            wchar_t actions[8] = {};
            wchar_t runner_temp[2] = {};
            if (GetEnvironmentVariableW(L"GITHUB_ACTIONS", actions, 8) == 4 &&
                wcscmp(actions, L"true") == 0 &&
                GetEnvironmentVariableW(L"RUNNER_TEMP", runner_temp, 2) > 0 &&
                !self->m_scan &&
                ((self->m_rows.size() == 2 &&
                    ((w_param >= 1 && w_param <= 4) || (w_param >= 7 && w_param <= 11))) ||
                 (self->m_rows.size() == 48 && self->m_result_provider &&
                    (w_param == 0 || w_param == 5 || w_param == 6 || (w_param >= 12 && w_param <= 15))))) {
                if (w_param == 0) {
                    SetWindowLongPtrW(window, DWLP_MSGRESULT, static_cast<LRESULT>(
                        self->m_result_provider->test_select_all_keyups() + 1));
                    return TRUE;
                }
                if (w_param >= 13) {
                    const LRESULT value = w_param == 13 ?
                        static_cast<LRESULT>(g_audit_probe_selection_snapshots.load() + 1) :
                        w_param == 14 ? static_cast<LRESULT>(self->m_test_physical_editor_dispatches + 1) :
                        (self->m_test_bulk_commands_probed ? 1 : 0);
                    SetWindowLongPtrW(window, DWLP_MSGRESULT, value);
                    return TRUE;
                }
                if (w_param == 12) self->m_test_bulk_commands_probed = false;
                self->m_test_action_reentry = static_cast<int>(w_param);
                SetWindowLongPtrW(window, DWLP_MSGRESULT, TRUE);
                return TRUE;
            }
            SetWindowLongPtrW(window, DWLP_MSGRESULT, FALSE);
            return TRUE;
        }
        case WM_AUDIT_TEST_LIBRARY_FAILURE: {
            wchar_t actions[8] = {};
            wchar_t runner_temp[2] = {};
            if (GetEnvironmentVariableW(L"GITHUB_ACTIONS", actions, 8) == 4 &&
                wcscmp(actions, L"true") == 0 &&
                GetEnvironmentVariableW(L"RUNNER_TEMP", runner_temp, 2) > 0) {
                self->m_test_fail_next_library_enumeration = true;
                metadb_handle_list empty;
                self->request_scope(audit_scope::library, empty);
            }
            return TRUE;
        }
#endif
        case WM_AUDIT_START:
            self->on_start_scan();
            return TRUE;
        case WM_AUDIT_PROGRESS:
        case WM_AUDIT_DONE: {
            const std::uint64_t token = static_cast<std::uint32_t>(w_param) |
                (static_cast<std::uint64_t>(static_cast<std::uint32_t>(l_param)) << 32);
            const auto state = self->m_scan;
            if (!state || state->token != token) return TRUE;
            if (message == WM_AUDIT_PROGRESS) {
#if defined(FB2K_ENABLE_TEST_PROBES)
                ++self->m_test_scan_progress_accepted;
#endif
                self->on_progress(state->progress_done.load(), state->progress_total.load());
            } else if (state->completed.load(std::memory_order_acquire)) {
#if defined(FB2K_ENABLE_TEST_PROBES)
                if (self->m_test_hold_scan_completion) {
                    ++self->m_test_scan_completions_held;
                    return TRUE;
                }
#endif
                self->on_scan_done(state->completion_aborted.load(std::memory_order_relaxed));
            }
            return TRUE;
        }
        case WM_DESTROY:
            if (self->m_modeless_registered) {
                modeless_dialog_manager::g_remove(window);
                self->m_modeless_registered = false;
            }
            self->save_state();
            return TRUE;
        case WM_NCDESTROY:
            g_audit_window = nullptr;
            SetWindowLongPtrW(window, DWLP_USER, 0);
            self->m_window = nullptr;
            delete self;
            return TRUE;
        }
        return FALSE;
    }

    static void shutdown_active() {
        if (g_audit_window == nullptr || !IsWindow(g_audit_window)) return;
        auto* existing = reinterpret_cast<audit_window*>(
            GetWindowLongPtrW(g_audit_window, DWLP_USER));
        if (existing == nullptr) {
            DestroyWindow(g_audit_window);
            return;
        }
        existing->shutdown_now();
    }

    static void show(audit_scope scope, metadb_handle_list_cref seed) {
        if (g_audit_window != nullptr && IsWindow(g_audit_window)) {
            auto* existing = reinterpret_cast<audit_window*>(
                GetWindowLongPtrW(g_audit_window, DWLP_USER));
            if (existing != nullptr) existing->request_scope(scope, seed);
            if (IsIconic(g_audit_window)) ShowWindow(g_audit_window, SW_RESTORE);
            else ShowWindow(g_audit_window, SW_SHOW);
            SetForegroundWindow(g_audit_window);
            return;
        }

        auto* instance = new audit_window(scope, seed);
        HWND window = CreateDialogParamW(
            core_api::get_my_instance(),
            MAKEINTRESOURCEW(IDD_PHYSICAL_METADATA_AUDIT),
            core_api::get_main_window(),
            dialog_proc,
            reinterpret_cast<LPARAM>(instance));
        if (window == nullptr) {
            delete instance;
            popup_message::g_show(
                "Windows could not create the Physical Metadata Audit window.",
                "Metadata Isolation");
            return;
        }
        ShowWindow(window, instance->show_command());
        UpdateWindow(window);
    }

private:
    void shutdown_now() {
        if (m_scan) {
            m_scan->cancel_requested.store(true);
            m_scan->logger.finish(
                "CANCELLED",
                "FOOBAR_SHUTDOWN",
                {log_flag("read_only", true)});
            m_scan.reset();
        }
        m_pending_scan = false;
        m_pending_seed.remove_all();
        save_state();
        DestroyWindow(m_window);
    }

    audit_scope m_scope;
    metadb_handle_list m_seed;
    HWND m_window = nullptr;
    HWND m_list = nullptr;
    HWND m_progress = nullptr;
    Microsoft::WRL::ComPtr<AuditDetailProvider> m_detail_provider;
    Microsoft::WRL::ComPtr<AuditResultList> m_result_provider;
    HWND m_accessible_detail = nullptr;
    UINT m_dpi = 96;
    fb2k::CCoreDarkModeHooks m_dark;
    dialog_tooltips m_tooltips;
    std::shared_ptr<scan_state> m_scan;
    std::uint64_t m_last_scan_token = 0;
    std::vector<physical_audit_row> m_rows;
    int m_column_widths[column_count] = {};
    bool m_column_visible[column_count] = {};
    bool m_close_when_done = false;
    bool m_pending_scan = false;
#if defined(FB2K_ENABLE_TEST_PROBES)
    bool m_test_bulk_commands_probed = false;
    bool m_test_hold_scan_completion = false;
    unsigned m_test_scan_completions_held = 0;
    unsigned m_test_scan_progress_accepted = 0;
    bool m_test_fail_next_library_enumeration = false;
    int m_test_action_reentry = 0;
    unsigned m_test_physical_editor_dispatches = 0;
    size_t m_test_physical_editor_targets = 0;
    size_t m_test_physical_editor_virtual_targets = 0;
#endif
    bool m_modeless_registered = false;
    bool m_refreshing_list = false;
    audit_scope m_pending_scope = audit_scope::library;
    metadb_handle_list m_pending_seed;
};

class audit_mainmenu_commands : public mainmenu_commands {
public:
    t_uint32 get_command_count() override { return 1; }
    GUID get_command(t_uint32 index) override {
        if (index != 0) uBugCheck();
        return guids::audit_mainmenu_command;
    }
    void get_name(t_uint32 index, pfc::string_base& output) override {
        if (index != 0) uBugCheck();
        output = "Audit physical metadata...";
    }
    bool get_description(t_uint32 index, pfc::string_base& output) override {
        if (index != 0) return false;
        output =
            "Scans the Media Library read-only for embedded-Cue files whose physical core tags "
            "are empty, incomplete, different from unique global Cue values, or require review.";
        return true;
    }
    GUID get_parent() override { return guids::audit_mainmenu_group; }
    void execute(t_uint32 index, service_ptr_t<service_base>) override {
        if (index != 0) uBugCheck();
        show_physical_metadata_audit_library();
    }
};

mainmenu_group_popup_factory g_audit_mainmenu_group(
    guids::audit_mainmenu_group,
    mainmenu_groups::library,
    mainmenu_commands::sort_priority_dontcare,
    "Metadata Isolation");

mainmenu_commands_factory_t<audit_mainmenu_commands> g_audit_mainmenu_commands;

} // namespace

#if defined(FB2K_ENABLE_TEST_PROBES)
void read_audit_internal_state_for_test(pfc::string_base& output) {
    output << "audit_column_restore_pass=" << (g_audit_probe_columns_pass.load() ? "true" : "false") << "\n"
           << "audit_column_restore_detail=" << g_audit_probe_columns_detail.c_str() << "\n"
           << "audit_model_rows=" << g_audit_probe_model_rows.load() << "\n"
           << "audit_filtered_rows=" << g_audit_probe_filtered_rows.load() << "\n"
           << "audit_native_rows=" << g_audit_probe_native_rows.load() << "\n"
           << "audit_insert_result=" << g_audit_probe_insert_result.load() << "\n"
           << "audit_insert_error=" << g_audit_probe_insert_error.load() << "\n"
           << "audit_list_style=" << g_audit_probe_list_style.load() << "\n"
           << "audit_list_unicode=" << g_audit_probe_list_unicode.load() << "\n"
           << "audit_cached_valid=" << g_audit_probe_cached_valid.load() << "\n"
           << "audit_resolved_valid=" << g_audit_probe_resolved_valid.load() << "\n"
           << "audit_handles_equal=" << g_audit_probe_handles_equal.load() << "\n"
           << "audit_actual_rows=" << g_audit_probe_actual_rows.load() << "\n"
           << "audit_filter_index=" << g_audit_probe_filter.load() << "\n"
           << "audit_list_visible="
           << (g_audit_probe_list_visible.load() ? "true" : "false") << "\n";
}
#endif

void show_physical_metadata_audit_library() {
    metadb_handle_list empty;
    audit_window::show(audit_scope::library, empty);
}

void show_physical_metadata_audit_selection(metadb_handle_list_cref selection) {
    audit_window::show(audit_scope::selection, selection);
}

void shutdown_physical_metadata_audit() {
    audit_window::shutdown_active();
}

} // namespace metadata_isolation
