// android/app/src/main/kotlin/com/example/shadowburnv2/CoreWatcherService.java

package com.example.shadowburnv2;

import android.app.ActivityOptions;
import android.app.AlarmManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.app.usage.UsageEvents;
import android.app.usage.UsageStats;
import android.app.usage.UsageStatsManager;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.os.Build;
import android.os.IBinder;
import android.os.PowerManager;
import android.util.Log;
import androidx.core.app.NotificationCompat;
import java.util.Arrays;
import java.util.List;

public class CoreWatcherService extends Service {
    private static final String TAG = "CerberusDiag";
    private static final String CHANNEL_ID = "CoreWatcherActiveChannel_v3";
    private static final int NOTIFICATION_ID = 7777;
    private static final int RESURRECT_REQUEST_CODE = 9999;
    private static final long PATROL_INTERVAL_MS = 120L;
    private static final long USAGE_LOOKBACK_MS = 3500L;
    private static final long BOOT_CATCHUP_LOOKBACK_MS = 120000L;
    private static final long BOOT_CATCHUP_WINDOW_MS = 15000L;
    private static final long POST_GRACE_LOOKBACK_MS = 16000L;
    private static final long POST_GRACE_WINDOW_MS = 2500L;
    private static final long GRACE_DURATION_MS = 15000L;
    private static final long ALARM_MIN_INTERVAL_MS = 55000L;
    private static final long ALARM_DELAY_MS = 60000L;
    private static final long BRING_COOLDOWN_MS = 150L;

    private PowerManager.WakeLock wakeLock = null;
    private volatile boolean isRunning = false;
    private volatile boolean isStopping = false;
    private Thread patrolThread = null;
    private long lastAlarmScheduledMs = 0L;
    private long lastBringToFrontMs = 0L;
    private volatile String currentTrackedForegroundPkg = "";
    private volatile boolean loggedGraceSkip = false;
    private volatile long graceExpiredAtMs = 0L;
    private volatile long watchdogStartedAtMs = 0L;

    public static volatile long emergencyGraceUntil = 0L;

    private static final List<String> EMERGENCY_WHITELIST = Arrays.asList(
        "com.google.android.dialer",
        "com.android.dialer",
        "com.samsung.android.dialer",
        "com.miui.dialer",
        "com.google.android.apps.messaging",
        "com.android.mms",
        "com.samsung.android.messaging",
        "com.miui.mms",
        "com.android.server.telecom",
        "com.android.incallui",
        "com.google.android.incallui",
        "com.samsung.android.incallui",
        "com.android.contacts",
        "com.google.android.contacts"
    );

    public static boolean isPenaltyActiveInPrefs(Context context) {
        if (context == null) return false;
        SharedPreferences prefs = context.getSharedPreferences(
            "FlutterSharedPreferences",
            Context.MODE_PRIVATE
        );
        return prefs.getBoolean("flutter.cerberus_penalty_active", false)
            || prefs.getBoolean("cerberus_penalty_active", false);
    }

    public static void grantEmergencyGrace(Context context) {
        emergencyGraceUntil = System.currentTimeMillis() + GRACE_DURATION_MS;
        if (context != null) {
            try {
                if (isPenaltyActiveInPrefs(context)) {
                    Intent graceIntent = new Intent(context, CoreWatcherService.class);
                    graceIntent.setAction("ACTION_EMERGENCY_GRACE");
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        context.startForegroundService(graceIntent);
                    } else {
                        context.startService(graceIntent);
                    }
                }
            } catch (Throwable ignored) {}
        }
    }

    public static void clearEmergencyGrace(Context context) {
        emergencyGraceUntil = 0L;
        if (context != null) {
            try {
                if (isPenaltyActiveInPrefs(context)) {
                    Intent clearIntent = new Intent(context, CoreWatcherService.class);
                    clearIntent.setAction("ACTION_CLEAR_GRACE");
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        context.startForegroundService(clearIntent);
                    } else {
                        context.startService(clearIntent);
                    }
                }
            } catch (Throwable ignored) {}
        }
    }

    private String getHomeLauncherPackageName() {
        try {
            Intent intent = new Intent(Intent.ACTION_MAIN);
            intent.addCategory(Intent.CATEGORY_HOME);
            ResolveInfo resolveInfo = getPackageManager()
                .resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY);
            if (resolveInfo != null && resolveInfo.activityInfo != null) {
                return resolveInfo.activityInfo.packageName;
            }
        } catch (Throwable ignored) {}
        return "";
    }

    private int resolveSmallIcon() {
        int mipmapId = getResources().getIdentifier("ic_launcher", "mipmap", getPackageName());
        return mipmapId != 0 ? mipmapId : android.R.drawable.ic_dialog_info;
    }

    @Override
    public void onCreate() {
        super.onCreate();
        createNotificationChannel();
        ensureForegroundImmediate();
        Log.d(TAG, "onCreate channel=" + CHANNEL_ID);
    }

    private void ensureForegroundImmediate() {
        try {
            Intent notificationIntent = new Intent(this, MainActivity.class);
            notificationIntent.setFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK |
                Intent.FLAG_ACTIVITY_SINGLE_TOP |
                Intent.FLAG_ACTIVITY_REORDER_TO_FRONT |
                Intent.FLAG_ACTIVITY_NO_ANIMATION
            );

            int pendingFlags = (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M)
                ? (PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT)
                : PendingIntent.FLAG_UPDATE_CURRENT;

            PendingIntent pendingIntent = PendingIntent.getActivity(
                this,
                0,
                notificationIntent,
                pendingFlags
            );

            Notification notification = new NotificationCompat.Builder(this, CHANNEL_ID)
                .setContentTitle("CERBÈRE ACTIF")
                .setContentText("Zone de pénalité surveillée en arrière-plan.")
                .setSmallIcon(resolveSmallIcon())
                .setContentIntent(pendingIntent)
                .setOngoing(true)
                .setPriority(NotificationCompat.PRIORITY_DEFAULT)
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                .setCategory(NotificationCompat.CATEGORY_SERVICE)
                .build();

            startForeground(NOTIFICATION_ID, notification);
        } catch (Throwable t) {
            Log.e(TAG, "ensureForegroundImmediate error", t);
        }
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        ensureForegroundImmediate();
        String actionVal = (intent != null) ? intent.getAction() : null;
        boolean penaltyActive = isPenaltyActiveInPrefs(this);
        Log.d(TAG, "onStartCommand action=" + actionVal + " penalty=" + penaltyActive);

        if ("ACTION_STOP_COREWATCHER".equals(actionVal)) {
            stopWatcherCompletely();
            return START_NOT_STICKY;
        }

        if ("ACTION_CLEAR_GRACE".equals(actionVal)) {
            emergencyGraceUntil = 0L;
            loggedGraceSkip = false;
            graceExpiredAtMs = 0L;
            if (!penaltyActive) {
                stopWatcherCompletely();
                return START_NOT_STICKY;
            }
            startWatchdogLoop();
            return START_STICKY;
        }

        if ("ACTION_EMERGENCY_GRACE".equals(actionVal)) {
            emergencyGraceUntil = System.currentTimeMillis() + GRACE_DURATION_MS;
            loggedGraceSkip = false;
            graceExpiredAtMs = 0L;
            if (!penaltyActive) {
                stopWatcherCompletely();
                return START_NOT_STICKY;
            }
            startWatchdogLoop();
            return START_STICKY;
        }

        if (!penaltyActive) {
            stopWatcherCompletely();
            return START_NOT_STICKY;
        }

        isStopping = false;
        acquireWakeLockSafe();
        scheduleAlarmResurrection(false);
        startWatchdogLoop();

        return START_STICKY;
    }

    private void stopWatcherCompletely() {
        isStopping = true;
        isRunning = false;
        emergencyGraceUntil = 0L;
        currentTrackedForegroundPkg = "";
        loggedGraceSkip = false;
        graceExpiredAtMs = 0L;
        watchdogStartedAtMs = 0L;
        if (patrolThread != null) {
            try {
                patrolThread.interrupt();
            } catch (Throwable ignored) {}
            patrolThread = null;
        }
        cancelAlarmResurrection();
        releaseWakeLockSafe();
        try {
            stopForeground(true);
        } catch (Throwable ignored) {}
        stopSelf();
    }

    private void acquireWakeLockSafe() {
        try {
            PowerManager powerManager = (PowerManager) getSystemService(Context.POWER_SERVICE);
            if (powerManager != null && (wakeLock == null || !wakeLock.isHeld())) {
                wakeLock = powerManager.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "ShadowBurn::CoreWatcherWakeLock"
                );
                wakeLock.acquire(60L * 60L * 1000L);
            }
        } catch (Throwable ignored) {}
    }

    private void releaseWakeLockSafe() {
        try {
            if (wakeLock != null && wakeLock.isHeld()) {
                wakeLock.release();
            }
        } catch (Throwable ignored) {}
        wakeLock = null;
    }

    private void scheduleAlarmResurrection(boolean forceImmediate) {
        if (!isPenaltyActiveInPrefs(this) || isStopping) {
            cancelAlarmResurrection();
            return;
        }
        long now = System.currentTimeMillis();
        if (!forceImmediate && (now - lastAlarmScheduledMs) < ALARM_MIN_INTERVAL_MS) {
            return;
        }
        lastAlarmScheduledMs = now;

        try {
            Intent alarmIntent = new Intent(getApplicationContext(), BootReceiver.class);
            alarmIntent.setAction("ACTION_CERBERUS_RESURRECT");
            int flags = (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M)
                ? (PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT)
                : PendingIntent.FLAG_UPDATE_CURRENT;

            PendingIntent pi = PendingIntent.getBroadcast(
                getApplicationContext(),
                RESURRECT_REQUEST_CODE,
                alarmIntent,
                flags
            );
            AlarmManager am = (AlarmManager) getSystemService(Context.ALARM_SERVICE);

            if (am != null) {
                long triggerTime = now + (forceImmediate ? 1500L : ALARM_DELAY_MS);
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerTime, pi);
                } else {
                    am.setExact(AlarmManager.RTC_WAKEUP, triggerTime, pi);
                }
            }
        } catch (Throwable t) {
            t.printStackTrace();
        }
    }

    private void cancelAlarmResurrection() {
        try {
            Intent alarmIntent = new Intent(getApplicationContext(), BootReceiver.class);
            alarmIntent.setAction("ACTION_CERBERUS_RESURRECT");
            int flags = (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M)
                ? (PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT)
                : PendingIntent.FLAG_UPDATE_CURRENT;

            PendingIntent pi = PendingIntent.getBroadcast(
                getApplicationContext(),
                RESURRECT_REQUEST_CODE,
                alarmIntent,
                flags
            );
            AlarmManager am = (AlarmManager) getSystemService(Context.ALARM_SERVICE);
            if (am != null) {
                am.cancel(pi);
            }
        } catch (Throwable ignored) {}
    }

    @Override
    public void onTaskRemoved(Intent rootIntent) {
        super.onTaskRemoved(rootIntent);
        if (isStopping) return;
        try {
            if (isPenaltyActiveInPrefs(this)) {
                scheduleAlarmResurrection(true);
                Intent restartServiceIntent = new Intent(getApplicationContext(), CoreWatcherService.class);
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    getApplicationContext().startForegroundService(restartServiceIntent);
                } else {
                    getApplicationContext().startService(restartServiceIntent);
                }
            } else {
                stopWatcherCompletely();
            }
        } catch (Throwable t) {
            t.printStackTrace();
        }
    }

    private void bringAppToFrontInstant() {
        long now = System.currentTimeMillis();
        if ((now - lastBringToFrontMs) < BRING_COOLDOWN_MS) {
            return;
        }
        lastBringToFrontMs = now;
        currentTrackedForegroundPkg = "";
        Log.d(TAG, "bringAppToFrontInstant triggered");
        try {
            Intent launchIntent = new Intent(this, MainActivity.class);
            launchIntent.addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK |
                Intent.FLAG_ACTIVITY_SINGLE_TOP |
                Intent.FLAG_ACTIVITY_REORDER_TO_FRONT |
                Intent.FLAG_ACTIVITY_NO_ANIMATION
            );
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.JELLY_BEAN) {
                ActivityOptions opts = ActivityOptions.makeCustomAnimation(this, 0, 0);
                startActivity(launchIntent, opts.toBundle());
            } else {
                startActivity(launchIntent);
            }
        } catch (Throwable t) {
            Log.e(TAG, "bringAppToFrontInstant error", t);
        }
    }

    private void startWatchdogLoop() {
        if (isRunning && patrolThread != null && patrolThread.isAlive()) {
            return;
        }
        isRunning = true;
        watchdogStartedAtMs = System.currentTimeMillis();
        currentTrackedForegroundPkg = "";

        final String homeLauncherPkg = getHomeLauncherPackageName();
        final String selfPkg = getPackageName();
        Log.d(TAG, "Watchdog started launcher=" + homeLauncherPkg + " self=" + selfPkg);

        patrolThread = new Thread(() -> {
            boolean firstPass = true;
            while (isRunning && !isStopping) {
                try {
                    if (!firstPass) {
                        Thread.sleep(PATROL_INTERVAL_MS);
                    }
                    firstPass = false;

                    if (isStopping || !isPenaltyActiveInPrefs(CoreWatcherService.this)) {
                        stopWatcherCompletely();
                        break;
                    }

                    long nowMs = System.currentTimeMillis();
                    if (nowMs < emergencyGraceUntil) {
                        if (!loggedGraceSkip) {
                            loggedGraceSkip = true;
                            Log.d(TAG, "Grace active for " + (emergencyGraceUntil - nowMs) + "ms");
                        }
                        continue;
                    } else if (loggedGraceSkip) {
                        loggedGraceSkip = false;
                        graceExpiredAtMs = nowMs;
                        currentTrackedForegroundPkg = "";
                        Log.d(TAG, "Grace expired, resuming enforcement");
                    }

                    boolean isBootCatchup = watchdogStartedAtMs > 0L
                        && (nowMs - watchdogStartedAtMs) <= BOOT_CATCHUP_WINDOW_MS;
                    long lookback = USAGE_LOOKBACK_MS;
                    if (isBootCatchup) {
                        lookback = BOOT_CATCHUP_LOOKBACK_MS;
                    } else if (graceExpiredAtMs > 0L && (nowMs - graceExpiredAtMs) <= POST_GRACE_WINDOW_MS) {
                        lookback = POST_GRACE_LOOKBACK_MS;
                    }

                    String currentPkg = getForegroundPackageName(lookback, isBootCatchup);
                    if (currentPkg.isEmpty()) {
                        continue;
                    }

                    if (currentPkg.equals(selfPkg)
                        || currentPkg.equals(homeLauncherPkg)
                        || isPackageWhitelisted(currentPkg)) {
                        currentTrackedForegroundPkg = "";
                        continue;
                    }

                    Log.d(TAG, "Blocking external pkg=" + currentPkg);
                    bringAppToFrontInstant();
                } catch (InterruptedException e) {
                    break;
                } catch (Throwable ignored) {}
            }
        }, "CerberusInstantWatchdog");
        patrolThread.setDaemon(true);
        patrolThread.start();
    }

    private boolean isPackageWhitelisted(String pkg) {
        if (pkg == null || pkg.isEmpty()) return false;
        String exactOrLower = pkg.toLowerCase();
        for (String allowed : EMERGENCY_WHITELIST) {
            if (exactOrLower.equals(allowed)) {
                return true;
            }
        }
        return false;
    }

    private String findRecentPkgFromUsageStats(UsageStatsManager usm, long startMs, long endMs) {
        try {
            List<UsageStats> stats = usm.queryUsageStats(
                UsageStatsManager.INTERVAL_BEST,
                startMs,
                endMs
            );
            if (stats == null || stats.isEmpty()) return "";

            String bestPkg = "";
            long bestTime = 0L;
            for (UsageStats us : stats) {
                if (us == null) continue;
                String pkg = us.getPackageName();
                long lastUsed = us.getLastTimeUsed();
                if (pkg != null && !pkg.isEmpty() && lastUsed > bestTime) {
                    bestTime = lastUsed;
                    bestPkg = pkg;
                }
            }
            return bestPkg;
        } catch (Throwable ignored) {
            return "";
        }
    }

    private String getForegroundPackageName(long lookbackMs, boolean allowBootFallback) {
        try {
            UsageStatsManager usm = (UsageStatsManager) getSystemService(Context.USAGE_STATS_SERVICE);
            if (usm == null) return currentTrackedForegroundPkg;

            long now = System.currentTimeMillis();
            UsageEvents events = usm.queryEvents(now - lookbackMs, now);
            if (events != null) {
                UsageEvents.Event event = new UsageEvents.Event();
                String latestPkg = "";
                long latestTs = 0L;

                while (events.hasNextEvent()) {
                    events.getNextEvent(event);
                    int type = event.getEventType();
                    long ts = event.getTimeStamp();
                    if (type == UsageEvents.Event.ACTIVITY_RESUMED
                        || type == UsageEvents.Event.MOVE_TO_FOREGROUND) {
                        String pkg = event.getPackageName();
                        if (pkg != null && !pkg.isEmpty() && ts >= latestTs) {
                            latestTs = ts;
                            latestPkg = pkg;
                        }
                    } else if (type == UsageEvents.Event.ACTIVITY_STOPPED
                        || type == UsageEvents.Event.MOVE_TO_BACKGROUND) {
                        String pkg = event.getPackageName();
                        if (pkg != null && pkg.equals(currentTrackedForegroundPkg) && ts >= latestTs) {
                            currentTrackedForegroundPkg = "";
                        }
                    }
                }

                if (!latestPkg.isEmpty()) {
                    if (!latestPkg.equals(currentTrackedForegroundPkg)) {
                        Log.d(TAG, "Foreground event pkg=" + latestPkg);
                    }
                    currentTrackedForegroundPkg = latestPkg;
                    return latestPkg;
                }
            }

            if (allowBootFallback && currentTrackedForegroundPkg.isEmpty()) {
                String fallbackPkg = findRecentPkgFromUsageStats(usm, now - lookbackMs, now);
                if (!fallbackPkg.isEmpty()) {
                    Log.d(TAG, "Boot fallback pkg=" + fallbackPkg);
                    currentTrackedForegroundPkg = fallbackPkg;
                    return fallbackPkg;
                }
            }

            return currentTrackedForegroundPkg;
        } catch (Throwable t) {
            return currentTrackedForegroundPkg;
        }
    }

    @Override
    public void onDestroy() {
        isRunning = false;
        if (patrolThread != null) {
            try {
                patrolThread.interrupt();
            } catch (Throwable ignored) {}
            patrolThread = null;
        }
        if (!isStopping) {
            try {
                if (isPenaltyActiveInPrefs(this)) {
                    scheduleAlarmResurrection(true);
                    Intent restartServiceIntent = new Intent(getApplicationContext(), CoreWatcherService.class);
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        getApplicationContext().startForegroundService(restartServiceIntent);
                    } else {
                        getApplicationContext().startService(restartServiceIntent);
                    }
                } else {
                    cancelAlarmResurrection();
                    releaseWakeLockSafe();
                }
            } catch (Throwable ignored) {}
        }
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    private void createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel serviceChannel = new NotificationChannel(
                CHANNEL_ID,
                "Cerbère Watchdog",
                NotificationManager.IMPORTANCE_DEFAULT
            );
            serviceChannel.setDescription("Surveillance d'arrière-plan du Système");
            serviceChannel.setLockscreenVisibility(Notification.VISIBILITY_PUBLIC);
            serviceChannel.setShowBadge(false);

            NotificationManager manager = getSystemService(NotificationManager.class);
            if (manager != null) {
                manager.createNotificationChannel(serviceChannel);
            }
        }
    }
}
