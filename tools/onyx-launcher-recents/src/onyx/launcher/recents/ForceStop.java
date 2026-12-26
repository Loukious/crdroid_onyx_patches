package onyx.launcher.recents;

import android.app.ActivityManager;
import android.content.Context;
import android.util.Log;

final class ForceStop {
    private ForceStop() {}

    static boolean run(Context context, String packageName, int userId) {
        try {
            ActivityManager.class.getMethod("forceStopPackageAsUser", String.class, int.class)
                    .invoke(context.getSystemService(ActivityManager.class), packageName, userId);
            return true;
        } catch (ReflectiveOperationException | RuntimeException e) {
            Log.e("OnyxRecentsMenu", "Cannot force stop " + packageName, e);
            return false;
        }
    }
}
