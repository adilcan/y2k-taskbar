// Thin loader: imports a fresh copy of impl.js on every
// enable, so code changes apply with `gnome-extensions disable/enable`
// instead of a re-login. stylesheet.css also reloads itself on save.
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';

export default class Y2kTaskbar extends Extension {
    enable() {
        this._enabled = true;
        const gen = this._gen = (this._gen ?? 0) + 1;
        const dir = Gio.File.new_for_path(`${GLib.get_user_runtime_dir()}/y2k-taskbar`);
        try {
            dir.make_directory_with_parents(null);
        } catch {}
        const tmp = dir.get_child(`impl-${Date.now()}.js`);
        this.dir.get_child('impl.js').copy(tmp, Gio.FileCopyFlags.OVERWRITE, null, null);
        import(tmp.get_uri()).then(mod => {
            try {
                tmp.delete(null);
            } catch {}
            if (gen !== this._gen || !this._enabled)
                return;
            this._impl = new mod.Impl(this);
            this._impl.enable();
        }).catch(e => logError(e, 'y2k-taskbar'));
    }

    disable() {
        this._enabled = false;
        this._gen++;
        this._impl?.disable();
        this._impl = null;
    }
}
