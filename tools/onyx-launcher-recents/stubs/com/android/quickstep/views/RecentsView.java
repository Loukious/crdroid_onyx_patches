package com.android.quickstep.views;
public abstract class RecentsView extends android.view.ViewGroup {
    public RecentsView(android.content.Context context) { super(context); }
    public boolean canRemoveTaskView(TaskView view) { return false; }
    public void dismissTaskView(TaskView view, boolean removeTask) {}
    public void switchToScreenshot(Runnable done) {}
    public void finishRecentsAnimation(boolean toHome, boolean shouldPip, Runnable done) {}
}
