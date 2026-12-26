package com.android.systemui.shared.recents.model;
public class Task {
    public TaskKey key;
    public boolean isDockable;
    public android.content.ComponentName getTopComponent() { return null; }
    public static class TaskKey {
        public final int id = Integer.parseInt("0");
        public final int userId = Integer.parseInt("0");
        public final android.content.Intent baseIntent = null;
    }
}
