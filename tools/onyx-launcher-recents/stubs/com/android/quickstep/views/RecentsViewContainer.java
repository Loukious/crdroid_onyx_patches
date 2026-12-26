package com.android.quickstep.views;
public interface RecentsViewContainer extends com.android.launcher3.views.ActivityContext {
    static android.content.Context containerFromContext(android.content.Context context) { return null; }
    void returnToHomescreenAfterFreeformShortcut();
}
