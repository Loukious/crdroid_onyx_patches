package onyx.launcher.recents;

import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.LauncherApps;
import android.content.pm.PackageManager;
import android.content.res.ColorStateList;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.InsetDrawable;
import android.net.Uri;
import android.os.Process;
import android.os.UserHandle;
import android.util.Log;
import android.view.View;
import android.view.ViewGroup;
import android.widget.ImageView;
import android.widget.TextView;
import android.widget.Toast;

import com.android.launcher3.model.data.ItemInfo;
import com.android.launcher3.popup.SystemShortcut;
import com.android.launcher3.views.ActivityContext;
import com.android.quickstep.views.DesktopTaskView;
import com.android.quickstep.views.GroupedTaskView;
import com.android.quickstep.views.RecentsView;
import com.android.quickstep.views.RecentsViewContainer;
import com.android.quickstep.views.TaskContainer;
import com.android.quickstep.views.TaskView;
import com.android.systemui.shared.recents.model.Task;
import com.android.systemui.shared.system.ActivityManagerWrapper;

import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

/**
 * Extra options for the app menu in Recents: uninstall, lock, floating window and kill.
 *
 * <p>The builder calls this class from thin wrappers around five launcher methods. Every entry point
 * falls back to what the launcher does on its own when something goes wrong.
 */
public final class RecentsMenu {
    private static final String TAG = "OnyxRecentsMenu";
    private static final String FORCE_STOP = "android.permission.FORCE_STOP_PACKAGES";
    private static final String START_FREEFORM = "com.libremobileos.permission.START_FREEFORM";
    private static final String FREEFORM_PACKAGE = "com.libremobileos.freeform";
    private static final String FREEFORM_ACTION = "com.libremobileos.freeform.START_FREEFORM";

    /** Space around the padlock, as a part of the size of the arrow. */
    private static final float PADLOCK_INSET = 0.2f;

    /** Set while the cards fly out after "Clear all", when some of them have to stay. */
    private static volatile boolean sClearing;
    /** Tasks that "Clear all" may remove, or null to let the launcher remove all of them. */
    private static volatile int[] sTasksToClear;

    private RecentsMenu() {}

    /** Returns the menu options of the launcher with ours added. */
    public static List shortcuts(List original, TaskView taskView, TaskContainer taskContainer) {
        try {
            return build(original, taskView, taskContainer);
        } catch (Throwable t) {
            Log.e(TAG, "Keeping the original menu", t);
            return original;
        }
    }

    private static List build(List original, TaskView taskView, TaskContainer taskContainer) {
        Context context = taskView.getContext();
        ActivityContext target =
                (ActivityContext) RecentsViewContainer.containerFromContext(context);
        ArrayList<Object> menu = new ArrayList<>(original);

        boolean singleApp = taskContainer != null && !(taskView instanceof GroupedTaskView)
                && !(taskView instanceof DesktopTaskView);
        if (singleApp) {
            App app = App.of(taskContainer);
            if (app != null) {
                int index = after(menu, "$AppInfo", "$SplitSelectSystemShortcut");
                if (!isSystemApp(context, app)) {
                    menu.add(index++, new Uninstall(target, taskContainer, taskView, app));
                }
                menu.add(index++, new Lock(target, taskContainer, taskView, app));
                if (canOpenFloating(context, taskContainer)
                        && find(menu, "$FreeformSystemShortcut") < 0) {
                    index = Math.max(index, after(menu, "$PinSystemShortcut", "$Install"));
                    menu.add(index, new Floating(target, taskContainer, taskView, app));
                }
            }
        }
        addKill(menu, context, target, taskView);
        return menu;
    }

    /** Kill also removes the card, so it takes the place of the launcher's "Clear". */
    private static void addKill(ArrayList<Object> menu, Context context, ActivityContext target,
            TaskView taskView) {
        RecentsView recents = taskView.getRecentsView();
        if (recents == null || !recents.canRemoveTaskView(taskView)
                || context.checkSelfPermission(FORCE_STOP) != PackageManager.PERMISSION_GRANTED) {
            return;
        }
        List<App> apps = App.allOf(taskView);
        if (apps.isEmpty()) return;
        Kill kill = new Kill(target, taskView, apps);
        int clear = find(menu, "$RemoveTaskSystemShortcut");
        if (clear >= 0) {
            menu.set(clear, kill);
        } else {
            menu.add(kill);
        }
    }

    /**
     * Class names only decide on the order here. An option that was renamed in a newer launcher ends
     * up in another place, and nothing else.
     */
    private static int find(List<Object> menu, String suffix) {
        for (int i = menu.size() - 1; i >= 0; i--) {
            if (menu.get(i).getClass().getName().endsWith(suffix)) return i;
        }
        return -1;
    }

    private static int after(List<Object> menu, String... suffixes) {
        int index = 0;
        for (String suffix : suffixes) index = Math.max(index, find(menu, suffix) + 1);
        return index;
    }

    // Padlock on the cards of locked apps

    /** Called when a card gets its task. Cards are reused, so this also takes the padlock off. */
    public static void showLockState(TaskView taskView) {
        try {
            int arrowId = resource(taskView, "id", "icon_arrow", 0);
            if (arrowId == 0) return;
            boolean locked = !(taskView instanceof DesktopTaskView)
                    && isLocked(taskView, LockedApps.get(taskView.getContext()));
            showLockState(taskView, arrowId, locked);
        } catch (Throwable t) {
            Log.e(TAG, "Showing the padlock", t);
        }
    }

    /** The arrow next to the app name turns into a padlock. It still opens the menu. */
    private static void showLockState(View view, int arrowId, boolean locked) {
        if (view.getId() == arrowId && view instanceof ImageView) {
            ImageView arrow = (ImageView) view;
            // The arrow of this view is kept as its tag while the padlock is shown.
            Object original = arrow.getTag(arrowId);
            if (locked && original == null) {
                Drawable padlock = arrow.getContext().getDrawable(
                        resource(arrow, "drawable", "ic_lock", android.R.drawable.ic_lock_lock));
                if (padlock == null || arrow.getDrawable() == null) return;
                padlock = new InsetDrawable(padlock, PADLOCK_INSET);
                int color = iconColor(arrow);
                if (color != 0) padlock.setTint(color);
                arrow.setTag(arrowId, arrow.getDrawable());
                arrow.setImageDrawable(padlock);
            } else if (!locked && original != null) {
                arrow.setTag(arrowId, null);
                arrow.setImageDrawable((Drawable) original);
            }
        } else if (view instanceof ViewGroup) {
            ViewGroup group = (ViewGroup) view;
            for (int i = 0; i < group.getChildCount(); i++) {
                showLockState(group.getChildAt(i), arrowId, locked);
            }
        }
    }

    // Clear all

    /** Called before "Clear all". Returns whether it should go on. */
    public static boolean beforeClearAll(RecentsView recents) {
        sClearing = false;
        sTasksToClear = null;
        try {
            Context context = recents.getContext();
            Set<String> locked = LockedApps.get(context);
            if (locked.isEmpty()) return true;
            ArrayList<Integer> unlocked = new ArrayList<>();
            boolean anyLocked = false;
            for (int i = 0; i < ((ViewGroup) recents).getChildCount(); i++) {
                View child = ((ViewGroup) recents).getChildAt(i);
                if (!(child instanceof TaskView)) continue;
                if (isLocked((TaskView) child, locked)) {
                    anyLocked = true;
                } else {
                    for (Object container : ((TaskView) child).getTaskContainers()) {
                        unlocked.add(((TaskContainer) container).getTask().key.id);
                    }
                }
            }
            if (!anyLocked) return true;
            if (unlocked.isEmpty()) {
                toast(context, "All apps are locked");
                return false;
            }
            int[] tasks = new int[unlocked.size()];
            for (int i = 0; i < tasks.length; i++) tasks[i] = unlocked.get(i);
            sTasksToClear = tasks;
            sClearing = true;
        } catch (Throwable t) {
            Log.e(TAG, "Clearing all apps", t);
            sTasksToClear = null;
        }
        return true;
    }

    /** Called once the cards started to fly out. */
    public static void afterClearAll() {
        sClearing = false;
    }

    /** Whether the card stays in place while the others fly out. */
    public static boolean keepsCard(TaskView taskView) {
        try {
            return sClearing && isLocked(taskView, LockedApps.get(taskView.getContext()));
        } catch (Throwable t) {
            Log.e(TAG, "Checking a card", t);
            return false;
        }
    }

    /** Removes the unlocked tasks only. Returns false to let the launcher remove all tasks. */
    public static boolean removeUnlockedTasks(ActivityManagerWrapper activityManager) {
        int[] tasks = sTasksToClear;
        sTasksToClear = null;
        if (tasks == null) return false;
        for (int task : tasks) {
            try {
                activityManager.removeTask(task);
            } catch (Throwable t) {
                Log.e(TAG, "Removing task " + task, t);
            }
        }
        return true;
    }

    private static boolean isLocked(TaskView taskView, Set<String> locked) {
        for (App app : App.allOf(taskView)) {
            if (locked.contains(app.id())) return true;
        }
        return false;
    }

    // Helpers

    private static boolean isSystemApp(Context context, App app) {
        try {
            ApplicationInfo info = context.getSystemService(LauncherApps.class)
                    .getApplicationInfo(app.packageName, 0, app.user);
            return info == null || (info.flags & ApplicationInfo.FLAG_SYSTEM) != 0;
        } catch (Exception e) {
            return true;
        }
    }

    private static boolean canOpenFloating(Context context, TaskContainer taskContainer) {
        if (!taskContainer.getTask().isDockable || context.checkSelfPermission(START_FREEFORM)
                != PackageManager.PERMISSION_GRANTED) {
            return false;
        }
        try {
            return context.getPackageManager().getApplicationInfo(FREEFORM_PACKAGE, 0).enabled;
        } catch (PackageManager.NameNotFoundException e) {
            return false;
        }
    }

    private static void toast(Context context, String text) {
        Toast.makeText(context, text, Toast.LENGTH_SHORT).show();
    }

    /** Resources are looked up by name, as their numbers change with every launcher version. */
    private static int resource(View view, String type, String name, int fallback) {
        Context context = view.getContext();
        int id = context.getResources().getIdentifier(name, type, context.getPackageName());
        return id != 0 ? id : fallback;
    }

    /** The color of the launcher's own menu icons, or 0. */
    private static int iconColor(View view) {
        int id = resource(view, "color", "materialColorOnSurface", 0);
        return id != 0 ? view.getContext().getColor(id) : 0;
    }

    /** An app in Recents, for the user it runs as. */
    private static final class App {
        final String packageName;
        final int userId;
        final UserHandle user;

        private App(String packageName, int userId, UserHandle user) {
            this.packageName = packageName;
            this.userId = userId;
            this.user = user;
        }

        String id() {
            return userId + ":" + packageName;
        }

        static App of(TaskContainer container) {
            Task task = container.getTask();
            if (task == null || task.key == null) return null;
            ComponentName component = task.getTopComponent();
            String name = component != null ? component.getPackageName()
                    : task.key.baseIntent.getPackage();
            if (name == null || name.isEmpty()) return null;
            ItemInfo info = container.getItemInfo();
            UserHandle user = info != null && info.user != null ? info.user
                    : Process.myUserHandle();
            return new App(name, task.key.userId, user);
        }

        static List<App> allOf(TaskView taskView) {
            ArrayList<App> apps = new ArrayList<>();
            Set<String> seen = new LinkedHashSet<>();
            for (Object container : taskView.getTaskContainers()) {
                App app = of((TaskContainer) container);
                if (app != null && seen.add(app.id())) apps.add(app);
            }
            return apps;
        }
    }

    /** A menu option. The label is set here, so that it does not need a string resource. */
    private abstract static class Option extends SystemShortcut {
        final TaskView mTaskView;
        private final CharSequence mText;

        Option(ActivityContext target, ItemInfo info, TaskView taskView, int icon,
                CharSequence text) {
            super(icon, android.R.string.ok, target, info, taskView);
            mTaskView = taskView;
            mText = text;
        }

        @Override
        public void setIconAndLabelFor(View iconView, TextView labelView) {
            super.setIconAndLabelFor(iconView, labelView);
            labelView.setText(mText);
            // Not all of the icons follow the theme on their own.
            int color = iconColor(iconView);
            if (color != 0) iconView.setBackgroundTintList(ColorStateList.valueOf(color));
        }

        @Override
        public final void onClick(View view) {
            try {
                dismissTaskMenuView();
                run(mTaskView.getContext());
            } catch (Throwable t) {
                Log.e(TAG, "Option failed: " + mText, t);
            }
        }

        abstract void run(Context context) throws Exception;

        static CharSequence text(View view, String name, String fallback) {
            int id = resource(view, "string", name, 0);
            return id != 0 ? view.getContext().getText(id) : fallback;
        }
    }

    private static final class Uninstall extends Option {
        private final App mApp;

        Uninstall(ActivityContext target, TaskContainer container, TaskView view, App app) {
            super(target, container.getItemInfo(), view,
                    resource(view, "drawable", "ic_uninstall_no_shadow",
                            android.R.drawable.ic_menu_delete),
                    text(view, "uninstall_drop_target_label", "Uninstall"));
            mApp = app;
        }

        @Override
        void run(Context context) {
            context.startActivity(
                    new Intent(Intent.ACTION_DELETE, Uri.fromParts("package", mApp.packageName, null))
                            .putExtra(Intent.EXTRA_USER, mApp.user)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        }
    }

    private static final class Lock extends Option {
        private final App mApp;

        Lock(ActivityContext target, TaskContainer container, TaskView view, App app) {
            super(target, container.getItemInfo(), view,
                    resource(view, "drawable", "ic_lock", android.R.drawable.ic_lock_lock),
                    LockedApps.get(view.getContext()).contains(app.id())
                            ? "Unlock in recents" : "Lock in recents");
            mApp = app;
        }

        @Override
        void run(Context context) {
            boolean locked = LockedApps.toggle(context, mApp.id());
            // The same app can have several cards.
            ViewGroup recents = mTaskView.getRecentsView();
            for (int i = 0; recents != null && i < recents.getChildCount(); i++) {
                View child = recents.getChildAt(i);
                if (child instanceof TaskView) showLockState((TaskView) child);
            }
            toast(context, locked ? "Locked. Clear all keeps this app" : "Unlocked");
        }
    }

    private static final class Floating extends Option {
        private final App mApp;
        private final Task mTask;

        Floating(ActivityContext target, TaskContainer container, TaskView view, App app) {
            super(target, container.getItemInfo(), view,
                    resource(view, "drawable", "ic_caption_desktop_button_foreground",
                            android.R.drawable.ic_menu_crop),
                    text(view, "recent_task_option_freeform", "Freeform"));
            mApp = app;
            mTask = container.getTask();
        }

        @Override
        void run(Context context) {
            RecentsView recents = mTaskView.getRecentsView();
            Context app = context.getApplicationContext();
            Intent intent = new Intent(FREEFORM_ACTION)
                    .setPackage(FREEFORM_PACKAGE)
                    .putExtra("packageName", mApp.packageName)
                    .putExtra("activityName", mTask.getTopComponent().getClassName())
                    .putExtra("userId", mApp.userId)
                    .putExtra("taskId", mTask.key.id);
            RecentsViewContainer container =
                    (RecentsViewContainer) RecentsViewContainer.containerFromContext(context);
            // The same steps as the launcher's own freeform option.
            recents.switchToScreenshot(() ->
                    recents.finishRecentsAnimation(true /* toHome */, false /* shouldPip */, () -> {
                        container.returnToHomescreenAfterFreeformShortcut();
                        recents.post(() -> app.sendBroadcast(intent));
                    }));
        }
    }

    private static final class Kill extends Option {
        private final List<App> mApps;

        Kill(ActivityContext target, TaskView view, List<App> apps) {
            super(target, view.getItemInfo(), view,
                    resource(view, "drawable", "ic_remove_task_option",
                            android.R.drawable.ic_menu_close_clear_cancel),
                    "Kill");
            mApps = apps;
        }

        @Override
        void run(Context context) {
            RecentsView recents = mTaskView.getRecentsView();
            if (recents != null) recents.dismissTaskView(mTaskView, true /* removeTask */);
            Context app = context.getApplicationContext();
            new Thread(() -> {
                boolean stopped = true;
                for (App killed : mApps) stopped &= ForceStop.run(app, killed.packageName, killed.userId);
                if (stopped) {
                    app.getMainExecutor().execute(
                            () -> toast(app, mApps.size() > 1 ? "Apps killed" : "App killed"));
                }
            }, "onyx-force-stop").start();
        }
    }
}
