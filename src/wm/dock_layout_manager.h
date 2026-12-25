// Copyright 2012 The Chromium Authors
// Copyright 2026 Reion Wong <reionwong@gmail.com>
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE.chromium file.
//
// Upstream: chromium/src/ash/shelf/shelf_layout_manager.{h,cc}
// Revision: 7acd40ddefff49c9d36144999aafdbb674dbd07a

#ifndef CUTEFISH_WM_DOCK_LAYOUT_MANAGER_H_
#define CUTEFISH_WM_DOCK_LAYOUT_MANAGER_H_

#include <map>
#include <memory>
#include <set>
#include <optional>
#include <vector>

#include "base/geometry.h"
#include "base/signal.h"
#include "base/timer.h"
#include "core/main_loop.h"
#include "wm/types.h"
#include "wm/window_observer.h"

namespace cutefish::wm {

class Desk;
class Window;
class WindowManager;

enum class DockAutoHideBehavior {
    Never,
    Always,
    WhenObstructed,
};

enum class DockVisibilityState {
    Visible,
    AutoHide,
};

enum class DockAutoHideState {
    Shown,
    Hidden,
};

enum class WorkspaceState {
    Default,
    Maximized,
    Fullscreen,
};

// Must be destroyed before the WindowManager it observes.
class DockLayoutManager : public WindowObserver
{
public:
    static constexpr int kRevealStripPx = 5;
    static constexpr int kAutoHideDelayMs = 200;
    static constexpr int kSlideDurationMs = 200;

    explicit DockLayoutManager(WindowManager *manager);
    ~DockLayoutManager() override;

    DockAutoHideBehavior behavior() const { return m_behavior; }
    void setBehavior(DockAutoHideBehavior behavior);

    void setSessionStarting(bool starting);

    void setSessionEnding(bool ending);

    // Anything not treated as a dock is Visible and Shown.
    DockVisibilityState visibilityState(const Window *dock) const;
    DockAutoHideState autoHideState(const Window *dock) const;

    WorkspaceState workspaceStateFor(const base::Rect &output) const;

    void update();

    // `frameTimeMs` is on the output frame clock. Called before each frame is drawn.
    void advance(double frameTimeMs);
    bool isSliding(const Window *dock) const;

    // A desk switch crossing a fullscreen or maximized desk drives the
    // rise itself: 0 is sunk past the edge, 1 is home. While a rise is
    // active it, not the slide below, places the dock; ending it syncs
    // the slide state to wherever the rise had reached.
    void setStripRise(Window *dock, double fraction);
    // While strip-driven (the menu bar during a live desk switch) the
    // layout does not touch the window's presentation at all: the
    // strip alone places it, so its slide never fights the layout's.
    void setStripDriven(Window *dock, bool driven);
    // Ends strip driving, syncing the entry to the placement the strip
    // landed on (shown home, or sunk hidden) so the layout's next
    // present does not replay its slide from a stale offset.
    void endStripDriven(Window *dock, bool shown);
    void endStripRise(Window *dock);
    bool hasStripRise(const Window *dock) const;

    void onWindowBoundsChanged(Window *window, const base::Rect &oldBounds) override;
    void onWindowFullscreenBarsChanged(Window *) override { update(); }
    void onWindowStateTypeChanged(Window *window, WindowStateType oldType) override;
    void onWindowVisibilityChanged(Window *window, bool visible) override;
    void onWindowTransientParentChanged(Window *window, Window *oldParent) override;

private:
    void onWindowAdded(cutefish::wm::Window *window);
    void onWindowRemoved(cutefish::wm::Window *window);
    void onPointerMoved(const base::PointF &location);

private:
    struct Dock {
        DockVisibilityState visibility = DockVisibilityState::Visible;
        DockAutoHideState autoHide = DockAutoHideState::Shown;
        ScreenEdge edge = ScreenEdge::Bottom;
        base::Timer autoHideTimer {core::mainLoop()};
        bool pointerOver = false;
        bool sliding = false;
        double slideStarted = -1;
        base::Point slideFrom;
        base::Point slideTo;
        base::Point offset;
        bool parked = false;
        uint64_t revealedOver = 0;
        int revealSent = 0;
        uint64_t pushed = 0;
    };

    Dock *dockFor(Window *window);
    const Dock *dockFor(const Window *window) const;
    void enter(Window *dock, Dock &entry);
    void updateDock(Window *dock, Dock &entry);
    void updateAutoHideStateNow(Window *dock);
    // `ignoreOverview` asks what the visibility would be with no overview
    // up: the desk's own answer, for the end of an overview drive that
    // has to land on the desk the user is exiting to, which may not be
    // the desk the overview was entered from.
    DockVisibilityState computeVisibility(const Window *dock, const base::Rect &output,
                                          bool ignoreOverview = false) const;
    DockVisibilityState visibilityForWorkspace(const Window *dock, WorkspaceState workspace,
                                               bool ignoreOverview) const;
    // The workspace as the given desk sees it, whether or not its
    // windows are the ones currently showing: while a desk switch is
    // in flight both desks' windows are on screen and a live scan
    // answers for the wrong desk.
    WorkspaceState workspaceStateForDesk(const Desk *desk, const base::Rect &output) const;
    Window *fullscreenWindowForDesk(const Desk *desk, const base::Rect &output) const;
    // The desk an overview drive lands on: the ending desk while a
    // switch is in flight, else the active one.
    const Desk *driveTargetDesk() const;
    bool deskSwitchInFlight() const;
    DockAutoHideState computeAutoHideState(const Window *dock, const Dock &entry,
                                           DockVisibilityState visibility, const base::Rect &output,
                                           bool revealing, const Desk *forDesk = nullptr) const;
    // The offset the dock rests at under the given reading: home when it
    // shows, sunk past its edge when it does not.
    base::Point restOffset(const Window *dock, const Dock &entry, const base::Rect &output,
                           bool ignoreOverview) const;
    // Re-aims a live overview drive at the current desk: `to` always
    // tracks the overview's empty-desk target, and `from` re-anchors to
    // the current desk's own rest offset while the overview is fully
    // shown (or just starting to leave), so the way out lerps 1:1 to
    // wherever the user is actually going.
    void refreshOverviewDrive(Window *dock, Dock &entry, bool anchorFrom);
    bool isAwayForSession() const { return m_sessionStarting || m_sessionEnding; }
    const Window *topmostWindowFor(const base::Rect &output) const;
    Window *fullscreenWindowFor(const base::Rect &output) const;
    bool fullscreenCapturesPointer(const base::Rect &output, const Desk *forDesk = nullptr) const;
    bool isTopBar(const Window *dock, const Dock &entry, const base::Rect &output) const;
    void updateReveal(Window *dock, Dock &entry);
    bool isLaunchpadShowing(const base::Rect &output) const;
    void applyAutoHideState(Window *dock, Dock &entry, DockAutoHideState state);
    void slideTo(Window *dock, Dock &entry, const base::Point &offset);
    void present(Window *dock, Dock &entry);
    void requestFrame();

    WindowManager *m_manager = nullptr;
    DockAutoHideBehavior m_behavior = DockAutoHideBehavior::Never;
    bool m_sessionStarting = false;
    bool m_sessionEnding = false;
    std::map<Window *, std::unique_ptr<Dock>> m_docks;
    std::map<Window *, double> m_stripRise;
    std::set<Window *> m_stripDriven;
    // While the overview is opening or closing, each dock's offset is
    // interpolated by the overview's own progress: a touchpad swipe
    // half-way shows the dock half-way, 1:1. `from` is the placement of
    // the desk at the end it returns to (captured as drawn when the
    // drive starts, re-anchored to that desk's rest offset while the
    // overview is shown) and `to` is the overview's empty-desk target,
    // so both ends of the trip land exactly where the layout rests:
    // no teleport back home and no timed slide replaying the trip.
    struct OverviewDrive {
        base::Point from;
        base::Point to;
    };
    std::map<Window *, OverviewDrive> m_overviewDrives;
    std::optional<base::PointF> m_pointer;
    double m_overviewProgress = 0;
    std::vector<base::Subscription> m_managerSignals;
};

} // namespace cutefish::wm

#endif // CUTEFISH_WM_DOCK_LAYOUT_MANAGER_H_
