//! Not in upstream RustDesk. Clicks and the wheel in programs that take no mouse
//! messages: WPF and XAML look where the real cursor is, and which window is on
//! top there. What is at a point is found and operated through UI Automation,
//! the way screen readers do it.

use windows::{
    core::{Interface, Result},
    Win32::{
        Foundation::{HWND, POINT, RECT},
        System::Com::{
            CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_INPROC_SERVER,
            COINIT_MULTITHREADED,
        },
        UI::Accessibility::*,
    },
};

struct Com;

impl Drop for Com {
    fn drop(&mut self) {
        unsafe { CoUninitialize() };
    }
}

pub struct Elements {
    automation: IUIAutomation2,
    all: IUIAutomationCondition,
    cache: IUIAutomationCacheRequest,
    // The last one, as the others need it.
    _com: Com,
}

impl Elements {
    /// To be used in this thread only.
    pub fn new() -> Result<Self> {
        unsafe {
            CoInitializeEx(None, COINIT_MULTITHREADED).ok()?;
            let com = Com;
            let automation: IUIAutomation2 =
                CoCreateInstance(&CUIAutomation8, None, CLSCTX_INPROC_SERVER)?;
            // It would bring the program to the front.
            automation.SetAutoSetFocus(false)?;
            // Some programs answer a click only once the dialog it opens is
            // closed.
            automation.SetConnectionTimeout(1000)?;
            automation.SetTransactionTimeout(1000)?;
            let cache = automation.CreateCacheRequest()?;
            for property in [
                UIA_BoundingRectanglePropertyId,
                UIA_ControlTypePropertyId,
                UIA_IsOffscreenPropertyId,
            ] {
                cache.AddProperty(property)?;
            }
            Ok(Self {
                all: automation.ControlViewCondition()?,
                automation,
                cache,
                _com: com,
            })
        }
    }

    /// The left button went down at `from` in `top` and up at `to`. False if
    /// nothing there can be operated.
    pub fn click(&self, window: HWND, top: HWND, from: POINT, to: POINT, double: bool) -> bool {
        let moved = (to.x - from.x).abs() > 4 || (to.y - from.y).abs() > 4;
        let act = |element: &IUIAutomationElement| {
            if click_text(element, from, moved.then_some(to), double).is_some() {
                return true;
            }
            !moved && click(element, double).is_some()
        };
        // In WPF the entries of a drop-down list or menu can only be used as
        // parts of the box or menu that opened it.
        self.find(top, from, false, &act) || top != window && self.find(window, from, true, &act)
    }

    /// Up is positive, one notch is 120.
    pub fn wheel(&self, window: HWND, at: POINT, delta: i32) -> bool {
        self.find(window, at, false, &|element| {
            scroll(element, delta).is_some()
        })
    }

    // Tries what is at a point, the innermost first. With `opened` only what is
    // in a list or menu that is open.
    fn find(
        &self,
        window: HWND,
        at: POINT,
        opened: bool,
        act: &dyn Fn(&IUIAutomationElement) -> bool,
    ) -> bool {
        unsafe {
            self.automation
                .ElementFromHandleBuildCache(window, &self.cache)
        }
        .map_or(false, |root| self.find_in(&root, at, opened, act, 0))
    }

    fn find_in(
        &self,
        element: &IUIAutomationElement,
        at: POINT,
        opened: bool,
        act: &dyn Fn(&IUIAutomationElement) -> bool,
        depth: u32,
    ) -> bool {
        let kind = unsafe { element.CachedControlType() }.unwrap_or_default();
        let opens = kind == UIA_ComboBoxControlTypeId || kind == UIA_MenuItemControlTypeId;
        let children =
            unsafe { element.FindAllBuildCache(TreeScope_Children, &self.all, &self.cache) };
        if let (Ok(children), true) = (children, depth < 60) {
            // A later one covers those before it.
            for i in (0..unsafe { children.Length() }.unwrap_or(0)).rev() {
                let Ok(child) = (unsafe { children.GetElement(i) }) else {
                    continue;
                };
                if (is_at(&child, at) || opened || has_no_size(&child))
                    && self.find_in(&child, at, opened && !opens, act, depth + 1)
                {
                    return true;
                }
            }
        }
        !opened && is_at(element, at) && act(element)
    }
}

fn is_at(element: &IUIAutomationElement, at: POINT) -> bool {
    let rect = unsafe { element.CachedBoundingRectangle() }.unwrap_or_default();
    at.x >= rect.left
        && at.x < rect.right
        && at.y >= rect.top
        && at.y < rect.bottom
        && !unsafe { element.CachedIsOffscreen() }.map_or(false, |b| b.as_bool())
}

// Such as some that only hold others.
fn has_no_size(element: &IUIAutomationElement) -> bool {
    unsafe { element.CachedBoundingRectangle() }.unwrap_or_default() == RECT::default()
}

// Not `SetFocus` of UI Automation, which brings the window to the front.
fn focus(element: &IUIAutomationElement) {
    const SELFLAG_TAKEFOCUS: i32 = 1;
    if let Some(legacy) =
        pattern::<IUIAutomationLegacyIAccessiblePattern>(element, UIA_LegacyIAccessiblePatternId)
    {
        let _ = unsafe { legacy.Select(SELFLAG_TAKEFOCUS) };
    }
}

// None if the element does not have it. The result of the calls that follow does
// not matter: it is an error if the program shows a dialog meanwhile, or if the
// element is disabled.
fn pattern<T: Interface>(element: &IUIAutomationElement, id: UIA_PATTERN_ID) -> Option<T> {
    unsafe { element.GetCurrentPatternAs(id) }.ok()
}

fn click(element: &IUIAutomationElement, double: bool) -> Option<()> {
    let invoke = || {
        let invoke: IUIAutomationInvokePattern = pattern(element, UIA_InvokePatternId)?;
        let _ = unsafe { invoke.Invoke() };
        Some(())
    };
    let toggle = || {
        let toggle: IUIAutomationTogglePattern = pattern(element, UIA_TogglePatternId)?;
        let _ = unsafe { toggle.Toggle() };
        Some(())
    };
    let select = || {
        let item: IUIAutomationSelectionItemPattern = pattern(element, UIA_SelectionItemPatternId)?;
        let _ = unsafe { item.Select() };
        focus(element);
        Some(())
    };
    let expand = || {
        let item: IUIAutomationExpandCollapsePattern =
            pattern(element, UIA_ExpandCollapsePatternId)?;
        let _ = unsafe {
            if item.CurrentExpandCollapseState() == Ok(ExpandCollapseState_Expanded) {
                item.Collapse()
            } else {
                item.Expand()
            }
        };
        Some(())
    };
    #[allow(non_upper_case_globals)]
    match unsafe { element.CachedControlType() }.ok()? {
        UIA_ListItemControlTypeId
        | UIA_DataItemControlTypeId
        | UIA_TreeItemControlTypeId
        | UIA_TabItemControlTypeId
        | UIA_RadioButtonControlTypeId => {
            if double {
                invoke().or_else(expand).or_else(select)
            } else {
                select().or_else(invoke)
            }
        }
        UIA_ButtonControlTypeId
        | UIA_SplitButtonControlTypeId
        | UIA_CheckBoxControlTypeId
        | UIA_ComboBoxControlTypeId
        | UIA_MenuItemControlTypeId
        | UIA_HyperlinkControlTypeId => toggle().or_else(invoke).or_else(expand).or_else(select),
        _ => invoke(),
    }
}

// Puts the caret there, or selects up to `to`.
fn click_text(
    element: &IUIAutomationElement,
    from: POINT,
    to: Option<POINT>,
    double: bool,
) -> Option<()> {
    let kind = unsafe { element.CachedControlType() }.ok()?;
    if kind != UIA_EditControlTypeId && kind != UIA_DocumentControlTypeId {
        return None;
    }
    unsafe {
        focus(element);
        let Some(text) = pattern::<IUIAutomationTextPattern>(element, UIA_TextPatternId) else {
            return Some(());
        };
        let select = || -> Result<()> {
            let mut range = text.RangeFromPoint(from)?;
            if double {
                range.ExpandToEnclosingUnit(TextUnit_Word)?;
            } else if let Some(to) = to {
                let mut end = text.RangeFromPoint(to)?;
                let start = TextPatternRangeEndpoint_Start;
                if range.CompareEndpoints(start, &end, start)? > 0 {
                    std::mem::swap(&mut range, &mut end);
                }
                let last = TextPatternRangeEndpoint_End;
                range.MoveEndpointByRange(last, &end, last)?;
            }
            range.Select()
        };
        let _ = select();
    }
    Some(())
}

fn scroll(element: &IUIAutomationElement, delta: i32) -> Option<()> {
    let area: IUIAutomationScrollPattern = pattern(element, UIA_ScrollPatternId)?;
    unsafe {
        if !area.CurrentVerticallyScrollable().ok()?.as_bool() {
            return None;
        }
        let at = area.CurrentVerticalScrollPercent().ok()?;
        // The part that is seen. A notch moves an eighth of it.
        let seen = area.CurrentVerticalViewSize().ok()?.clamp(0.01, 99.99);
        let notch = seen / 8.0 / (100.0 - seen) * 100.0;
        let next = at - notch * delta as f64 / 120.0;
        let _ = area.SetScrollPercent(UIA_ScrollPatternNoScroll, next.clamp(0.0, 100.0));
    }
    Some(())
}
