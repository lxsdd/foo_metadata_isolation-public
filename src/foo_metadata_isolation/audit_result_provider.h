#pragma once

// Included by physical_metadata_audit_ui.cpp after Windows/UIA/WRL headers.
// COM calls are marshalled back to the creating GUI STA (no FtmBase).
// No provider retains an audit_window or a metadata handle. Selection changes
// only the existing native ListView; Properties remains an explicit action.
namespace metadata_isolation {
namespace {

inline void disconnect_audit_provider(IRawElementProviderSimple* provider) {
    // UIA cannot disconnect from an input-synchronous SendMessage call.
    // Keep the COM object alive until an ordinary GUI callback can retire it.
    // fb2k::inMainThread always queues, including on the main thread (pinned SDK).
    Microsoft::WRL::ComPtr<IRawElementProviderSimple> keep(provider);
    const auto later = [keep] { UiaDisconnectProvider(keep.Get()); };
    if ((InSendMessageEx(nullptr) & ISMEX_SEND) != 0) {
        fb2k::inMainThread(later);
    } else if (UiaDisconnectProvider(provider) == RPC_E_CANTCALLOUT_ININPUTSYNCCALL) {
        fb2k::inMainThread(later);
    }
}

class AuditResultRow;
// HWND values can be reused after close. Include a process-lifetime instance
// serial so retained client identities cannot alias a newly opened dialog.
std::atomic<std::uint64_t> g_audit_result_instances{0};
#if defined(FB2K_ENABLE_TEST_PROBES)
std::atomic<std::uint64_t> g_audit_detach_checks{0};
std::atomic_bool g_audit_detach_pass{false};
#endif
class AuditResultList final : public Microsoft::WRL::RuntimeClass<
    Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>,
    IRawElementProviderSimple, IRawElementProviderFragment,
    IRawElementProviderFragmentRoot, ISelectionProvider> {
public:
    struct item { LPARAM model; std::wstring name; };
    explicit AuditResultList(HWND hwnd) : hwnd_(hwnd), instance_(++g_audit_result_instances) {}
    HWND window() const noexcept { return hwnd_; }
    std::uint64_t generation() const noexcept { return generation_; }
    std::uint64_t selection_revision() const noexcept { return selection_revision_; }
    std::uint64_t selection_requests() const noexcept { return selection_requests_; }
    void note_selection_request() noexcept { ++selection_requests_; }
    bool bulk_selection() const noexcept { return bulk_selection_; }
    bool begin_bulk_selection() noexcept {
        if (bulk_selection_) return false;
        bulk_selection_ = true;
        bulk_changed_ = false;
        return true;
    }
    bool end_bulk_selection() noexcept {
        bulk_selection_ = false;
        const bool changed = bulk_changed_;
        bulk_changed_ = false;
        return changed;
    }
    std::uint64_t instance() const noexcept { return instance_; }
    const std::vector<item>& items() const noexcept { return items_; }
    bool available() const noexcept { return hwnd_ && IsWindow(hwnd_); }
    bool visible() const noexcept {
        if (!available() || !IsWindowVisible(hwnd_)) return false;
        const HWND frame = GetAncestor(hwnd_, GA_ROOT);
        // Child visible styles survive minimizing a modeless native dialog.
        return frame && !IsIconic(frame);
    }
    bool enabled() const noexcept {
        if (!available()) return false;
        // IsWindowEnabled tests only this HWND's disabled style. Native input
        // also respects disabled ancestors. GA_PARENT excludes popup owners.
        for (HWND window = hwnd_; window; window = GetAncestor(window, GA_PARENT))
            if (!IsWindowEnabled(window)) return false;
        return true;
    }
    bool has_native_keyboard_focus() const noexcept {
        return visible() && enabled() &&
            ::GetFocus() == hwnd_ && GetForegroundWindow() == GetAncestor(hwnd_, GA_ROOT);
    }
#if defined(FB2K_ENABLE_TEST_PROBES)
    std::uint64_t test_focus_requests() const noexcept { return test_focus_requests_; }
    std::uint64_t test_select_all_keyups() const noexcept { return test_select_all_keyups_; }
    void note_test_select_all_keyup() noexcept { ++test_select_all_keyups_; }
#endif
    HRESULT action_status() const noexcept {
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!enabled()) return UIA_E_ELEMENTNOTENABLED;
        // A live but hidden list (or hidden ancestor) is not an input target.
        // Offscreen rows in a visible list remain navigable/scrollable.
        return visible() ? S_OK : UIA_E_INVALIDOPERATION;
    }
    void invalidate();
    void remember(AuditResultRow* row) { live_rows_.push_back(row); }
    void forget(AuditResultRow* row) {
        live_rows_.erase(std::remove(live_rows_.begin(), live_rows_.end(), row), live_rows_.end());
    }
    void append(LPARAM model, const wchar_t* name) { items_.push_back({model, name}); }
    void publish() {
        UiaRaiseStructureChangedEvent(this, StructureChangeType_ChildrenInvalidated, nullptr, 0);
    }
    void detach() {
#if defined(FB2K_ENABLE_TEST_PROBES)
        test_detaching_ = true;
#endif
        // UIA disconnection can reenter retained COM interfaces. Retire the
        // HWND before invalidating rows or calling any external cleanup.
        hwnd_ = nullptr;
        invalidate();
    }
    HRESULT row(int index, IRawElementProviderFragment** result);
    void selection_changed(const NMLISTVIEW& change) {
        const bool selection_changed = ((change.uNewState ^ change.uOldState) & LVIS_SELECTED) != 0;
        if (selection_changed) ++selection_revision_;
        if (selection_changed && bulk_selection_) { bulk_changed_ = true; return; }
        if (change.iItem < 0) {
            if (selection_changed && available())
                UiaRaiseAutomationEvent(this, UIA_Selection_InvalidatedEventId);
            return;
        }
        Microsoft::WRL::ComPtr<IRawElementProviderFragment> fragment;
        if (FAILED(row(change.iItem, &fragment)) || !fragment) return;
        Microsoft::WRL::ComPtr<IRawElementProviderSimple> provider;
        if (FAILED(fragment.As(&provider))) return;
        if ((change.uNewState ^ change.uOldState) & LVIS_SELECTED) {
            const bool selected = (change.uNewState & LVIS_SELECTED) != 0;
            UiaRaiseAutomationEvent(provider.Get(), selected ?
                (ListView_GetSelectedCount(hwnd_) == 1 ? UIA_SelectionItem_ElementSelectedEventId :
                    UIA_SelectionItem_ElementAddedToSelectionEventId) :
                UIA_SelectionItem_ElementRemovedFromSelectionEventId);
        }
        if ((change.uNewState & LVIS_FOCUSED) && !(change.uOldState & LVIS_FOCUSED))
            UiaRaiseAutomationEvent(provider.Get(), UIA_AutomationFocusChangedEventId);
    }

    IFACEMETHODIMP get_ProviderOptions(ProviderOptions* result) override {
        if (!result) return E_POINTER;
        *result = static_cast<ProviderOptions>(ProviderOptions_ServerSideProvider |
            ProviderOptions_UseComThreading | ProviderOptions_ProviderOwnsSetFocus);
        return S_OK;
    }
    IFACEMETHODIMP GetPatternProvider(PATTERNID pattern, IUnknown** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        if (pattern == UIA_SelectionPatternId)
            return QueryInterface(__uuidof(ISelectionProvider), reinterpret_cast<void**>(result));
        return S_OK;
    }
    IFACEMETHODIMP GetPropertyValue(PROPERTYID property, VARIANT* result) override {
        if (!result) return E_POINTER;
        VariantInit(result);
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        if (property == UIA_ControlTypePropertyId) {
            result->vt = VT_I4; result->lVal = UIA_ListControlTypeId;
        } else if (property == UIA_NamePropertyId) {
            result->vt = VT_BSTR;
            result->bstrVal = SysAllocString(L"Physical metadata audit results");
            if (!result->bstrVal) return E_OUTOFMEMORY;
        } else if (property == UIA_BoundingRectanglePropertyId) {
            // Expose the fragment's effective geometry through this interface
            // too. UIA's outer HWND router can still own the root rectangle.
            UiaRect bounds = {};
            const HRESULT hr = get_BoundingRectangle(&bounds);
            if (FAILED(hr)) return hr;
            SAFEARRAY* array = SafeArrayCreateVector(VT_R8, 0, 4);
            if (!array) return E_OUTOFMEMORY;
            double values[] = {bounds.left, bounds.top, bounds.width, bounds.height};
            for (LONG index = 0; index < 4; ++index) {
                const HRESULT put = SafeArrayPutElement(array, &index, &values[index]);
                if (FAILED(put)) { SafeArrayDestroy(array); return put; }
            }
            result->vt = VT_ARRAY | VT_R8;
            result->parray = array;
        } else if (property == UIA_IsOffscreenPropertyId) {
            UiaRect bounds = {};
            const HRESULT hr = get_BoundingRectangle(&bounds);
            if (FAILED(hr)) return hr;
            result->vt = VT_BOOL;
            result->boolVal = bounds.width <= 0 || bounds.height <= 0 ? VARIANT_TRUE : VARIANT_FALSE;
        } else if (property == UIA_IsControlElementPropertyId ||
                   property == UIA_IsContentElementPropertyId ||
                   property == UIA_IsKeyboardFocusablePropertyId ||
                   property == UIA_IsEnabledPropertyId ||
                   property == UIA_HasKeyboardFocusPropertyId) {
            result->vt = VT_BOOL;
            bool value = property != UIA_IsEnabledPropertyId || enabled();
            // The HWND can own native focus while a virtual row is the actual
            // focused UIA element. Never advertise both root and row as focused.
            if (property == UIA_HasKeyboardFocusPropertyId)
                value = has_native_keyboard_focus() &&
                    ListView_GetNextItem(hwnd_, -1, LVNI_FOCUSED) < 0;
            result->boolVal = value ? VARIANT_TRUE : VARIANT_FALSE;
        }
        return S_OK;
    }
    IFACEMETHODIMP get_HostRawElementProvider(IRawElementProviderSimple** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        return available() ? UiaHostProviderFromHwnd(hwnd_, result) : UIA_E_ELEMENTNOTAVAILABLE;
    }
    IFACEMETHODIMP Navigate(NavigateDirection direction, IRawElementProviderFragment** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        if (direction == NavigateDirection_FirstChild) return row(0, result);
        if (direction == NavigateDirection_LastChild) return row(static_cast<int>(items_.size()) - 1, result);
        return S_OK; // HWND host supplies parent and siblings.
    }
    IFACEMETHODIMP GetRuntimeId(SAFEARRAY** result) override {
        if (!result) return E_POINTER;
        *result = nullptr; // HWND supplies root identity.
        return available() ? S_OK : UIA_E_ELEMENTNOTAVAILABLE;
    }
    IFACEMETHODIMP get_BoundingRectangle(UiaRect* result) override {
        if (!result) return E_POINTER;
        *result = {};
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!visible()) return S_OK;
        RECT rect = {};
        if (!GetWindowRect(hwnd_, &rect)) return UIA_E_ELEMENTNOTAVAILABLE;
        *result = {static_cast<double>(rect.left), static_cast<double>(rect.top),
            static_cast<double>(rect.right - rect.left), static_cast<double>(rect.bottom - rect.top)};
        return S_OK;
    }
    IFACEMETHODIMP GetEmbeddedFragmentRoots(SAFEARRAY** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        return available() ? S_OK : UIA_E_ELEMENTNOTAVAILABLE;
    }
    IFACEMETHODIMP SetFocus() override {
#if defined(FB2K_ENABLE_TEST_PROBES)
        ++test_focus_requests_;
#endif
        HRESULT status = action_status();
        if (FAILED(status)) return status;
        const HWND frame = GetAncestor(hwnd_, GA_ROOT);
        if (!frame) return UIA_E_ELEMENTNOTAVAILABLE;
        // An explicit accessibility focus request must also activate a
        // re-shown modeless dialog. Never activate a hidden/disabled target.
        if (GetForegroundWindow() != frame) SetForegroundWindow(frame);
        status = action_status();
        if (FAILED(status)) return status;
        ::SetFocus(hwnd_);
        status = action_status();
        if (FAILED(status)) return status;
        return has_native_keyboard_focus() ? S_OK : UIA_E_INVALIDOPERATION;
    }
    IFACEMETHODIMP get_FragmentRoot(IRawElementProviderFragmentRoot** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        return QueryInterface(__uuidof(IRawElementProviderFragmentRoot), reinterpret_cast<void**>(result));
    }
    IFACEMETHODIMP ElementProviderFromPoint(double x, double y, IRawElementProviderFragment** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!(x >= (std::numeric_limits<LONG>::min)() && x <= (std::numeric_limits<LONG>::max)() &&
              y >= (std::numeric_limits<LONG>::min)() && y <= (std::numeric_limits<LONG>::max)()))
            return E_INVALIDARG;
        if (!visible()) return S_OK;
        RECT bounds = {};
        if (!GetWindowRect(hwnd_, &bounds)) return UIA_E_ELEMENTNOTAVAILABLE;
        // Native item hit testing can resolve content beyond the viewport.
        // Outside this fragment, including its right/bottom edges, return null.
        if (x < bounds.left || x >= bounds.right || y < bounds.top || y >= bounds.bottom)
            return S_OK;
        LVHITTESTINFO hit = {};
        hit.pt = {static_cast<LONG>(x), static_cast<LONG>(y)};
        ScreenToClient(hwnd_, &hit.pt);
        const int index = ListView_HitTest(hwnd_, &hit);
        if (index >= 0) {
            Microsoft::WRL::ComPtr<IRawElementProviderFragment> candidate;
            HRESULT hr = row(index, &candidate);
            if (FAILED(hr)) return hr;
            if (candidate) {
                UiaRect visible = {};
                hr = candidate->get_BoundingRectangle(&visible);
                if (FAILED(hr)) return hr;
                // Exclude clipped content and the native header/scrollbars.
                if (x >= visible.left && x < visible.left + visible.width &&
                    y >= visible.top && y < visible.top + visible.height)
                    return candidate.CopyTo(result);
            }
        }
        return QueryInterface(__uuidof(IRawElementProviderFragment), reinterpret_cast<void**>(result));
    }
    IFACEMETHODIMP GetFocus(IRawElementProviderFragment** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!has_native_keyboard_focus()) return S_OK;
        const int index = ListView_GetNextItem(hwnd_, -1, LVNI_FOCUSED);
        if (index >= 0) return row(index, result);
        return QueryInterface(__uuidof(IRawElementProviderFragment), reinterpret_cast<void**>(result));
    }
    IFACEMETHODIMP GetSelection(SAFEARRAY** result) override;
    IFACEMETHODIMP get_CanSelectMultiple(BOOL* result) override {
        if (!result) return E_POINTER;
        *result = FALSE;
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        *result = (GetWindowLongPtrW(hwnd_, GWL_STYLE) & LVS_SINGLESEL) == 0;
        return S_OK;
    }
    IFACEMETHODIMP get_IsSelectionRequired(BOOL* result) override {
        if (!result) return E_POINTER;
        *result = FALSE;
        return available() ? S_OK : UIA_E_ELEMENTNOTAVAILABLE;
    }
private:
    HWND hwnd_;
    const std::uint64_t instance_;
    std::uint64_t generation_ = 0;
    std::uint64_t selection_revision_ = 0;
    std::uint64_t selection_requests_ = 0;
    bool bulk_selection_ = false;
    bool bulk_changed_ = false;
#if defined(FB2K_ENABLE_TEST_PROBES)
    bool test_detaching_ = false;
    std::uint64_t test_focus_requests_ = 0;
    std::uint64_t test_select_all_keyups_ = 0;
#endif
    std::vector<item> items_;
    // Weak only: rows retain their root, so strong root->row links would cycle.
    std::vector<AuditResultRow*> live_rows_;
};

class AuditResultRow final : public Microsoft::WRL::RuntimeClass<
    Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>,
    IRawElementProviderSimple, IRawElementProviderFragment, ISelectionItemProvider,
    IScrollItemProvider> {
public:
    AuditResultRow(AuditResultList* owner, int index)
        : owner_(owner), generation_(owner->generation()), index_(index),
          model_(owner->items()[static_cast<size_t>(index)].model) { owner_->remember(this); }
    ~AuditResultRow() { owner_->forget(this); }
    bool available() const {
        if (!owner_->available() || owner_->generation() != generation_ || index_ < 0 ||
            static_cast<size_t>(index_) >= owner_->items().size()) return false;
        LVITEMW native = {};
        native.mask = LVIF_PARAM;
        native.iItem = index_;
        return ListView_GetItem(owner_->window(), &native) && native.lParam == model_ &&
            owner_->available() && owner_->generation() == generation_;
    }
    IFACEMETHODIMP get_ProviderOptions(ProviderOptions* result) override {
        return owner_->get_ProviderOptions(result);
    }
    IFACEMETHODIMP GetPatternProvider(PATTERNID pattern, IUnknown** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        if (pattern == UIA_SelectionItemPatternId)
            return QueryInterface(__uuidof(ISelectionItemProvider), reinterpret_cast<void**>(result));
        if (pattern == UIA_ScrollItemPatternId)
            return QueryInterface(__uuidof(IScrollItemProvider), reinterpret_cast<void**>(result));
        return S_OK;
    }
    IFACEMETHODIMP GetPropertyValue(PROPERTYID property, VARIANT* result) override {
        if (!result) return E_POINTER;
        VariantInit(result);
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        if (property == UIA_ControlTypePropertyId) {
            result->vt = VT_I4; result->lVal = UIA_ListItemControlTypeId;
        } else if (property == UIA_NamePropertyId) {
            result->vt = VT_BSTR;
            result->bstrVal = SysAllocString(owner_->items()[static_cast<size_t>(index_)].name.c_str());
            if (!result->bstrVal) return E_OUTOFMEMORY;
        } else if (property == UIA_IsControlElementPropertyId ||
                   property == UIA_IsContentElementPropertyId ||
                   property == UIA_IsKeyboardFocusablePropertyId ||
                   property == UIA_IsEnabledPropertyId ||
                   property == UIA_HasKeyboardFocusPropertyId ||
                   property == UIA_IsOffscreenPropertyId) {
            bool value = true;
            if (property == UIA_IsEnabledPropertyId) value = owner_->enabled();
            if (property == UIA_HasKeyboardFocusPropertyId)
                value = owner_->has_native_keyboard_focus() &&
                    (ListView_GetItemState(owner_->window(), index_, LVIS_FOCUSED) != 0);
            if (property == UIA_IsOffscreenPropertyId) {
                UiaRect rect = {};
                get_BoundingRectangle(&rect);
                value = rect.width <= 0 || rect.height <= 0;
            }
            result->vt = VT_BOOL; result->boolVal = value ? VARIANT_TRUE : VARIANT_FALSE;
        }
        return S_OK;
    }
    IFACEMETHODIMP get_HostRawElementProvider(IRawElementProviderSimple** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        return available() ? S_OK : UIA_E_ELEMENTNOTAVAILABLE;
    }
    IFACEMETHODIMP Navigate(NavigateDirection direction, IRawElementProviderFragment** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        if (direction == NavigateDirection_Parent)
            return owner_->QueryInterface(__uuidof(IRawElementProviderFragment), reinterpret_cast<void**>(result));
        if (direction == NavigateDirection_NextSibling) return owner_->row(index_ + 1, result);
        if (direction == NavigateDirection_PreviousSibling) return owner_->row(index_ - 1, result);
        return S_OK;
    }
    IFACEMETHODIMP GetRuntimeId(SAFEARRAY** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        int values[] = {UiaAppendRuntimeId, static_cast<int>(owner_->instance() >> 32),
            static_cast<int>(owner_->instance() & 0xffffffffu), static_cast<int>(generation_ >> 32),
            static_cast<int>(generation_ & 0xffffffffu), index_};
        SAFEARRAY* array = SafeArrayCreateVector(VT_I4, 0, 6);
        if (!array) return E_OUTOFMEMORY;
        for (LONG i = 0; i < 6; ++i) {
            const HRESULT hr = SafeArrayPutElement(array, &i, &values[i]);
            if (FAILED(hr)) { SafeArrayDestroy(array); return hr; }
        }
        *result = array;
        return S_OK;
    }
    IFACEMETHODIMP get_BoundingRectangle(UiaRect* result) override {
        if (!result) return E_POINTER;
        *result = {};
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!owner_->visible()) return S_OK;
        RECT rect = {}, client = {}, clipped = {};
        if (!ListView_GetItemRect(owner_->window(), index_, &rect, LVIR_BOUNDS)) return S_OK;
        GetClientRect(owner_->window(), &client);
        // Report only the visible portion; an offscreen row has empty bounds.
        HWND header = ListView_GetHeader(owner_->window());
        RECT header_rect = {};
        if (header && IsWindowVisible(header) && GetWindowRect(header, &header_rect)) {
            MapWindowPoints(nullptr, owner_->window(), reinterpret_cast<POINT*>(&header_rect), 2);
            client.top = (std::max)(client.top, header_rect.bottom);
        }
        if (!IntersectRect(&clipped, &rect, &client)) return S_OK;
        MapWindowPoints(owner_->window(), nullptr, reinterpret_cast<POINT*>(&clipped), 2);
        *result = {static_cast<double>(clipped.left), static_cast<double>(clipped.top),
            static_cast<double>(clipped.right - clipped.left), static_cast<double>(clipped.bottom - clipped.top)};
        return S_OK;
    }
    IFACEMETHODIMP GetEmbeddedFragmentRoots(SAFEARRAY** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        return available() ? S_OK : UIA_E_ELEMENTNOTAVAILABLE;
    }
    IFACEMETHODIMP SetFocus() override {
        HRESULT status = action_status();
        if (FAILED(status)) return status;
        const HWND list = owner_->window();
        const BOOL visible = ListView_EnsureVisible(list, index_, FALSE);
        status = action_status();
        if (FAILED(status)) return status;
        if (!visible) return UIA_E_INVALIDOPERATION;
        status = owner_->SetFocus();
        if (FAILED(status)) return status;
        status = action_status();
        if (FAILED(status)) return status;
        ListView_SetItemState(list, index_, LVIS_FOCUSED, LVIS_FOCUSED);
        // Native notifications can rebuild, hide or disable the input target,
        // or move focus to another live row/control without changing generation.
        status = action_status();
        if (FAILED(status)) return status;
        return owner_->has_native_keyboard_focus() &&
            ListView_GetNextItem(list, -1, LVNI_FOCUSED) == index_ ?
            S_OK : UIA_E_INVALIDOPERATION;
    }
    IFACEMETHODIMP get_FragmentRoot(IRawElementProviderFragmentRoot** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        return owner_->get_FragmentRoot(result);
    }
    IFACEMETHODIMP ScrollIntoView() override {
        HRESULT status = action_status();
        if (FAILED(status)) return status;
        // Native scrolling only. Do not select/focus a result or open physical
        // Properties merely because an accessibility client requests visibility.
        const BOOL visible = ListView_EnsureVisible(owner_->window(), index_, FALSE);
        // Scrolling can notify clients. Recheck identity and input eligibility.
        status = action_status();
        if (FAILED(status)) return status;
        return visible ? S_OK : UIA_E_INVALIDOPERATION;
    }
    IFACEMETHODIMP Select() override { return change_selection(true, true); }
    IFACEMETHODIMP AddToSelection() override { return change_selection(true, false); }
    IFACEMETHODIMP RemoveFromSelection() override { return change_selection(false, false); }
    IFACEMETHODIMP get_IsSelected(BOOL* result) override {
        if (!result) return E_POINTER;
        *result = FALSE;
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        *result = ListView_GetItemState(owner_->window(), index_, LVIS_SELECTED) != 0;
        return S_OK;
    }
    IFACEMETHODIMP get_SelectionContainer(IRawElementProviderSimple** result) override {
        if (!result) return E_POINTER;
        *result = nullptr;
        if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
        return owner_->QueryInterface(__uuidof(IRawElementProviderSimple), reinterpret_cast<void**>(result));
    }
private:
    HRESULT action_status() const {
        return available() ? owner_->action_status() : UIA_E_ELEMENTNOTAVAILABLE;
    }
    HRESULT change_selection(bool selected, bool replace) {
        HRESULT status = action_status();
        if (FAILED(status)) return status;
        const HWND list = owner_->window();
        const auto apply = [&](int index, bool value) -> HRESULT {
            const auto request = owner_->selection_requests();
            ListView_SetItemState(list, index, value ? LVIS_SELECTED : 0, LVIS_SELECTED);
            // A callback can issue another selection command without changing
            // this generation, even when its final selection is empty.
            // Preserve that newer intent instead of continuing or reporting
            // success for a command whose postimage was superseded.
            const HRESULT current = action_status();
            if (FAILED(current)) return current;
            if (owner_->selection_requests() != request + 1)
                return UIA_E_INVALIDOPERATION;
            const bool applied = index < 0 ? ListView_GetSelectedCount(list) == 0 :
                (ListView_GetItemState(list, index, LVIS_SELECTED) != 0) == value;
            return applied ? S_OK : UIA_E_INVALIDOPERATION;
        };
        if (replace) {
            status = apply(-1, false);
            if (FAILED(status)) return status;
        }
        // LVN_ITEMCHANGED uses the original production detail/button handler.
        return apply(index_, selected);
    }
    Microsoft::WRL::ComPtr<AuditResultList> owner_;
    std::uint64_t generation_;
    int index_;
    LPARAM model_;
};

inline void AuditResultList::invalidate() {
#if defined(FB2K_ENABLE_TEST_PROBES)
    if (test_detaching_) {
        // Actual WM_NCDESTROY checkpoint, before generation invalidation and
        // UIA disconnection. Exercise retained production COM interfaces while
        // the old native child is still in its destruction callback.
        bool pass = !available() && action_status() == UIA_E_ELEMENTNOTAVAILABLE;
        SAFEARRAY* selection = nullptr;
        pass = (GetSelection(&selection) == UIA_E_ELEMENTNOTAVAILABLE && !selection) && pass;
        if (selection) SafeArrayDestroy(selection);
        Microsoft::WRL::ComPtr<IRawElementProviderFragment> fragment;
        pass = (GetFocus(&fragment) == UIA_E_ELEMENTNOTAVAILABLE && !fragment) && pass;
        fragment.Reset();
        pass = (Navigate(NavigateDirection_FirstChild, &fragment) == UIA_E_ELEMENTNOTAVAILABLE &&
            !fragment) && pass;
        fragment.Reset();
        pass = (ElementProviderFromPoint(0, 0, &fragment) == UIA_E_ELEMENTNOTAVAILABLE &&
            !fragment) && pass;
        Microsoft::WRL::ComPtr<IRawElementProviderFragmentRoot> root;
        pass = (get_FragmentRoot(&root) == UIA_E_ELEMENTNOTAVAILABLE && !root) && pass;
        UiaRect bounds = {};
        pass = (get_BoundingRectangle(&bounds) == UIA_E_ELEMENTNOTAVAILABLE &&
            bounds.left == 0 && bounds.top == 0 && bounds.width == 0 && bounds.height == 0) && pass;
        VARIANT name;
        VariantInit(&name);
        pass = (GetPropertyValue(UIA_NamePropertyId, &name) == UIA_E_ELEMENTNOTAVAILABLE &&
            name.vt == VT_EMPTY) && pass;
        VariantClear(&name);
        BOOL multiple = TRUE;
        pass = (get_CanSelectMultiple(&multiple) == UIA_E_ELEMENTNOTAVAILABLE && !multiple) && pass;
        BOOL required = TRUE;
        pass = (get_IsSelectionRequired(&required) == UIA_E_ELEMENTNOTAVAILABLE && !required) && pass;
        pass = (SetFocus() == UIA_E_ELEMENTNOTAVAILABLE) && pass;
        Microsoft::WRL::ComPtr<IRawElementProviderFragment> child;
        pass = (row(0, &child) == UIA_E_ELEMENTNOTAVAILABLE && !child) && pass;
        // Pin a real retained row before its weak entry can be released by UIA.
        if (!live_rows_.empty()) {
            Microsoft::WRL::ComPtr<AuditResultRow> retained(live_rows_.front());
            BOOL selected = TRUE;
            pass = (retained->get_IsSelected(&selected) == UIA_E_ELEMENTNOTAVAILABLE &&
                !selected) && pass;
            pass = (retained->Select() == UIA_E_ELEMENTNOTAVAILABLE &&
                retained->AddToSelection() == UIA_E_ELEMENTNOTAVAILABLE &&
                retained->RemoveFromSelection() == UIA_E_ELEMENTNOTAVAILABLE &&
                retained->SetFocus() == UIA_E_ELEMENTNOTAVAILABLE &&
                retained->ScrollIntoView() == UIA_E_ELEMENTNOTAVAILABLE) && pass;
        } else pass = false; // The regression deliberately retains a real row.
        g_audit_detach_pass.store(pass);
        ++g_audit_detach_checks;
    }
#endif
    ++generation_; // Block SelectionItem actions before any queued COM cleanup.
    items_.clear();
    std::vector<Microsoft::WRL::ComPtr<IRawElementProviderSimple>> retiring;
    retiring.reserve(live_rows_.size());
    for (auto* row : live_rows_)
        retiring.emplace_back(static_cast<IRawElementProviderSimple*>(row));
    // Disconnection may release UIA's last reference. The snapshot pins every
    // provider while its destructor removes the weak entry from live_rows_.
    for (const auto& provider : retiring) disconnect_audit_provider(provider.Get());
}

inline HRESULT AuditResultList::row(int index, IRawElementProviderFragment** result) {
    if (!result) return E_POINTER;
    *result = nullptr;
    if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
    if (index < 0 || static_cast<size_t>(index) >= items_.size()) return S_OK;
    auto value = Microsoft::WRL::Make<AuditResultRow>(this, index);
    if (!value) return E_OUTOFMEMORY;
    // Never publish a cached physical identity for a mismatched native row.
    if (!value->available()) return UIA_E_ELEMENTNOTAVAILABLE;
    return value.CopyTo(result);
}

inline HRESULT AuditResultList::GetSelection(SAFEARRAY** result) {
    if (!result) return E_POINTER;
    *result = nullptr;
    if (!available()) return UIA_E_ELEMENTNOTAVAILABLE;
    const auto generation = generation_;
    const auto selection_revision = selection_revision_;
    const HWND list = hwnd_;
    const int expected = ListView_GetSelectedCount(list);
    const auto current = [&] {
        return available() && hwnd_ == list && generation_ == generation &&
            selection_revision_ == selection_revision;
    };
    if (!current()) return UIA_E_ELEMENTNOTAVAILABLE;
    SAFEARRAY* array = SafeArrayCreateVector(VT_UNKNOWN, 0, expected);
    if (!array) return E_OUTOFMEMORY;
    const auto reject = [&](HRESULT hr) {
        SafeArrayDestroy(array);
        return hr;
    };
    std::vector<Microsoft::WRL::ComPtr<ISelectionItemProvider>> selected;
    int index = -1;
    LONG position = 0;
    while ((index = ListView_GetNextItem(list, index, LVNI_SELECTED)) >= 0) {
        if (!current() || position >= expected)
            return reject(UIA_E_ELEMENTNOTAVAILABLE);
        Microsoft::WRL::ComPtr<IRawElementProviderFragment> value;
        HRESULT hr = row(index, &value);
        if (FAILED(hr)) return reject(hr);
        if (!value || !current()) return reject(UIA_E_ELEMENTNOTAVAILABLE);
        Microsoft::WRL::ComPtr<ISelectionItemProvider> item;
        hr = value.As(&item);
        if (FAILED(hr)) return reject(hr);
        hr = SafeArrayPutElement(array, &position, value.Get());
        if (FAILED(hr)) return reject(hr);
        selected.push_back(item);
        ++position;
    }
    // Return a complete snapshot or no array. Never publish null slots, a
    // partial physical selection, or rows replaced by a synchronous callback.
    if (!current() || position != expected ||
        ListView_GetSelectedCount(list) != expected || !current())
        return reject(UIA_E_ELEMENTNOTAVAILABLE);
    for (const auto& item : selected) {
        BOOL is_selected = FALSE;
        const HRESULT hr = item->get_IsSelected(&is_selected);
        if (FAILED(hr)) return reject(hr);
        if (!is_selected || !current()) return reject(UIA_E_ELEMENTNOTAVAILABLE);
    }
    *result = array;
    return S_OK;
}

inline LRESULT CALLBACK audit_result_accessibility_proc(HWND hwnd, UINT message,
        WPARAM wp, LPARAM lp, UINT_PTR id, DWORD_PTR context) {
    auto* provider = reinterpret_cast<AuditResultList*>(context);
    // Native key messages can reach an HWND through automation or queued input
    // even after its list/dialog became hidden or disabled. Block before the
    // SDK control changes selection or forwards Enter/Ctrl shortcuts.
    if (message >= WM_KEYFIRST && message <= WM_KEYLAST &&
        FAILED(provider->action_status()))
        return 0;
    if (message == WM_SETFOCUS && FAILED(provider->action_status())) {
        Microsoft::WRL::ComPtr<AuditResultList> keep(provider);
        // UIA's HWND proxy can focus the native control before/without calling
        // the fragment's SetFocus. Keep hidden/disabled results out of the
        // keyboard path without replacing normal visible HWND focus routing.
        if (::GetFocus() == hwnd) {
            HWND previous = reinterpret_cast<HWND>(wp);
            if (previous == hwnd || (previous &&
                (!IsWindow(previous) || !IsWindowVisible(previous) ||
                 !IsWindowEnabled(previous) ||
                 GetWindowThreadProcessId(previous, nullptr) != GetCurrentThreadId())))
                previous = nullptr;
            ::SetFocus(previous);
            if (::GetFocus() == hwnd) ::SetFocus(nullptr);
        }
        // The HWND proxy may already have announced the rejected focus.
        // Publish the real postimage so later visible focus requests are not
        // skipped merely because UIA retained that transient root identity.
        VARIANT before = {}, after = {};
        before.vt = after.vt = VT_BOOL;
        before.boolVal = VARIANT_TRUE;
        after.boolVal = VARIANT_FALSE;
        if (provider->available())
            UiaRaiseAutomationPropertyChangedEvent(
                provider, UIA_HasKeyboardFocusPropertyId, before, after);
        const HWND focused = ::GetFocus();
        if (focused)
            NotifyWinEvent(EVENT_OBJECT_FOCUS, focused, OBJID_CLIENT, CHILDID_SELF);
        return 0;
    }
    if (message == LVM_SETITEMSTATE && lp != 0 &&
        (reinterpret_cast<const LVITEMW*>(lp)->stateMask & LVIS_SELECTED) != 0 &&
        provider->available()) {
        Microsoft::WRL::ComPtr<AuditResultList> keep(provider);
        const LONG_PTR target = static_cast<LONG_PTR>(wp);
        const bool batch = target == -1;
        const bool single = target >= 0 && static_cast<size_t>(target) < provider->items().size();
        if (batch || single) {
            provider->note_selection_request();
            const auto generation = provider->generation();
            const auto revision = provider->selection_revision();
            const int before_count = ListView_GetSelectedCount(hwnd);
            const UINT before = single ? ListView_GetItemState(hwnd, static_cast<int>(target), LVIS_SELECTED) : 0;
            const LRESULT result = DefSubclassProc(hwnd, message, wp, lp);
            if (!provider->available() || provider->generation() != generation) return result;
            const int after_count = ListView_GetSelectedCount(hwnd);
            const UINT after = single ? ListView_GetItemState(hwnd, static_cast<int>(target), LVIS_SELECTED) : 0;
            // SDK SetSelectionImpl notifies only changed on-screen items.
            // Publish a missing single-item notification, or one batch
            // invalidation, from the actual native postimage.
            if ((batch && before_count != after_count) ||
                (single && before != after && provider->selection_revision() == revision)) {
                NMLISTVIEW change = {};
                change.hdr.hwndFrom = hwnd;
                change.hdr.idFrom = static_cast<UINT_PTR>(GetDlgCtrlID(hwnd));
                change.hdr.code = LVN_ITEMCHANGED;
                change.iItem = batch ? -1 : static_cast<int>(target);
                change.uChanged = LVIF_STATE;
                change.uOldState = batch ? (after_count < before_count ? LVIS_SELECTED : 0) : before;
                change.uNewState = batch ? (after_count > before_count ? LVIS_SELECTED : 0) : after;
                SendMessageW(GetParent(hwnd), WM_NOTIFY, static_cast<WPARAM>(change.hdr.idFrom),
                    reinterpret_cast<LPARAM>(&change));
            }
            return result;
        }
    }
    if (message == WM_KEYDOWN && wp == 'A' && (GetKeyState(VK_CONTROL) & 0x8000) != 0) {
        Microsoft::WRL::ComPtr<AuditResultList> keep(provider);
        // The pinned SDK emits LVN_KEYDOWN and then runs its own Ctrl+A.
        // Route once to the production handler; never let SDK fallback resume
        // bulk selection after our synchronous callback fence rejected it.
        NMLVKEYDOWN key = {};
        key.hdr.hwndFrom = hwnd;
        key.hdr.idFrom = static_cast<UINT_PTR>(GetDlgCtrlID(hwnd));
        key.hdr.code = LVN_KEYDOWN;
        key.wVKey = static_cast<WORD>(wp);
        SendMessageW(GetParent(hwnd), WM_NOTIFY, static_cast<WPARAM>(key.hdr.idFrom),
            reinterpret_cast<LPARAM>(&key));
        return 0;
    }
#if defined(FB2K_ENABLE_TEST_PROBES)
    if (message == WM_KEYUP && wp == 'A') {
        Microsoft::WRL::ComPtr<AuditResultList> keep(provider);
        const LRESULT result = DefSubclassProc(hwnd, message, wp, lp);
        if (provider->available()) provider->note_test_select_all_keyup();
        return result;
    }
#endif
    if (message == WM_GETOBJECT && static_cast<LONG>(lp) == UiaRootObjectId)
        return UiaReturnRawElementProvider(hwnd, wp, lp, provider);
    if (message == WM_NCDESTROY) {
        RemoveWindowSubclass(hwnd, audit_result_accessibility_proc, id);
        provider->detach();
        disconnect_audit_provider(provider);
        provider->Release();
    }
    return DefSubclassProc(hwnd, message, wp, lp);
}

} // namespace
} // namespace metadata_isolation
