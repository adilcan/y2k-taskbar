// Y2K taskbar logic (loaded by extension.js). Tags Dash to Panel's
// panels via global.dashToPanel so stylesheet.css can style the bar, the
// ArcMenu start button and the tray; every class is removed on disable.
// Separators: pinned launchers lotus-dock-sep-N.desktop (Exec=true) are drawn
// as a thin groove in a narrow slot; they can still be dragged and unpinned.
import Gio from 'gi://Gio';
import St from 'gi://St';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as AppFavorites from 'resource:///org/gnome/shell/ui/appFavorites.js';

const DTP = 'dash-to-panel@jderose9.github.com';
const SEP_ID = /^lotus-dock-sep-\d+\.desktop$/;
const SEP_WIDTH = 12;

export class Impl {
    constructor(ext) {
        this._ext = ext;
    }

    enable() {
        this._panels = new Map();
        this._stateId = Main.extensionManager.connect('extension-state-changed',
            (_m, ext) => ext.uuid === DTP && this._hookDtp());
        this._allowSepFavorites();
        this._hookDtp();
        this._watchCss();
    }

    disable() {
        Main.extensionManager.disconnect(this._stateId);
        this._restoreFavorites();
        this._unhookDtp();
        for (const [panel, s] of this._panels)
            this._revert(panel, s);
        this._panels = null;
        this._cssMonitor?.cancel();
        this._cssMonitor = null;
    }

    // Separator launchers are NoDisplay (kept out of the menu, the app grid and search),
    // and favorites drop NoDisplay apps: let only those through, for favorites only.
    _allowSepFavorites() {
        const fav = AppFavorites.getAppFavorites();
        const real = fav._parentalControlsManager;
        if (!real || real._lotusSep)
            return;
        const wrap = Object.create(real);
        wrap._lotusSep = true;
        wrap.shouldShowApp = info => SEP_ID.test(info?.get_id?.() ?? '') || real.shouldShowApp(info);
        fav._parentalControlsManager = wrap;
        this._favReal = real;
        fav.reload();
        fav.emit('changed');
    }

    _restoreFavorites() {
        if (!this._favReal)
            return;
        const fav = AppFavorites.getAppFavorites();
        fav._parentalControlsManager = this._favReal;
        this._favReal = null;
        fav.reload();
        fav.emit('changed');
    }

    _hookDtp() {
        const dtp = global.dashToPanel;
        if (dtp !== this._dtp) {
            this._unhookDtp();
            if (!dtp)
                return;
            this._dtp = dtp;
            this._dtpId = dtp.connect('panels-created', () => this._applyAll());
        }
        this._applyAll();
    }

    _unhookDtp() {
        try {
            if (this._dtpId)
                this._dtp.disconnect(this._dtpId);
        } catch {}
        this._dtp = null;
        this._dtpId = 0;
    }

    _applyAll() {
        for (const panel of this._dtp?.panels ?? []) {
            try {
                this._apply(panel);
            } catch (e) {
                logError(e, 'y2k-taskbar apply');
            }
        }
    }

    _apply(panel) {
        if (this._panels.has(panel))
            return;
        const s = {classes: []};
        const tag = (actor, ...cls) => {
            if (!actor)
                return;
            cls.forEach(c => actor.add_style_class_name(c));
            s.classes.push([actor, cls]);
        };
        tag(panel, 'y2k');
        tag(panel.panel, 'y2k-bar');
        tag(panel._rightBox, 'y2k-tray', 'y2k-tray-first');
        tag(panel.statusArea?.quickSettings?.container, 'y2k-tray');
        tag(panel.statusArea?.dateMenu?.container, 'y2k-tray', 'y2k-tray-last');

        s.seps = new Set();
        const box = panel.taskbar?._box;
        if (box) {
            s.box = box;
            s.addedId = box.connect('child-added', (_b, item) => this._sep(s, item));
            box.get_children().forEach(item => this._sep(s, item));
        }

        s.destroyId = panel.connect('destroy', () => {
            const st = this._panels?.get(panel);
            if (!st)
                return;
            this._panels.delete(panel);
            st.destroyId = 0;
            this._revert(panel, st);
        });
        this._panels.set(panel, s);
    }

    // a taskbar slot holding a separator launcher: narrow, contents hidden, inert on click
    _sep(s, item) {
        const icon = item.child?._delegate;
        if (!icon?.app || !SEP_ID.test(icon.app.get_id() ?? '') || s.seps.has(item))
            return;
        s.seps.add(item);
        item.set_width(SEP_WIDTH);
        item.showLabel = () => {};
        icon.add_style_class_name('y2k-sep');
        icon.activate = () => {};
        const inner = icon.get_child();
        if (inner)
            inner.opacity = 0;
        item.connect('destroy', () => s.seps?.delete(item));
    }

    _unsep(item) {
        const icon = item.child?._delegate;
        item.set_width(-1);
        delete item.showLabel;
        if (icon) {
            icon.remove_style_class_name('y2k-sep');
            delete icon.activate;
            const inner = icon.get_child();
            if (inner)
                inner.opacity = 255;
        }
    }

    _revert(panel, s) {
        if (s.destroyId)
            panel.disconnect(s.destroyId);
        try {
            if (s.addedId)
                s.box.disconnect(s.addedId);
        } catch {}
        for (const item of s.seps ?? []) {
            try {
                this._unsep(item);
            } catch {}
        }
        s.seps = null;
        // classes on Main.panel's own boxes must go, they outlive Dash to Panel
        for (const [actor, cls] of s.classes) {
            try {
                cls.forEach(c => actor.remove_style_class_name(c));
            } catch {}
        }
    }

    _watchCss() {
        const file = this._ext.dir.get_child('stylesheet.css');
        this._cssMonitor = file.monitor_file(Gio.FileMonitorFlags.NONE, null);
        this._cssMonitor.connect('changed', (_m, _f, _o, ev) => {
            if (ev !== Gio.FileMonitorEvent.CHANGES_DONE_HINT)
                return;
            const theme = St.ThemeContext.get_for_stage(global.stage).get_theme();
            theme.unload_stylesheet(file);
            theme.load_stylesheet(file);
        });
    }
}
