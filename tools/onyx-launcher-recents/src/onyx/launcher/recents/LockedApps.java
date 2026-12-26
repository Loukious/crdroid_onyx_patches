package onyx.launcher.recents;

import android.content.Context;
import android.content.SharedPreferences;

import java.util.HashSet;
import java.util.Set;

/** The apps that "Clear all" keeps, as "userId:package". */
final class LockedApps {
    private static final String FILE = "onyx_recents";
    private static final String KEY = "locked_apps";

    private LockedApps() {}

    private static SharedPreferences prefs(Context context) {
        return context.getApplicationContext().getSharedPreferences(FILE, Context.MODE_PRIVATE);
    }

    static Set<String> get(Context context) {
        // The returned set must not be changed.
        return new HashSet<>(prefs(context).getStringSet(KEY, Set.of()));
    }

    /** Returns whether the app is locked now. */
    static boolean toggle(Context context, String app) {
        Set<String> apps = get(context);
        boolean locked = apps.add(app);
        if (!locked) apps.remove(app);
        prefs(context).edit().putStringSet(KEY, apps).apply();
        return locked;
    }
}
