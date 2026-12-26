package com.android.launcher3.popup;
public abstract class SystemShortcut extends com.android.launcher3.model.data.ItemInfo implements android.view.View.OnClickListener {
    public SystemShortcut(int icon, int label, com.android.launcher3.views.ActivityContext target, com.android.launcher3.model.data.ItemInfo info, android.view.View view) {}
    public void setIconAndLabelFor(android.view.View icon, android.widget.TextView label) {}
    public void dismissTaskMenuView() {}
}
