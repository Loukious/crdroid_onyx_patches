"""Execute the real removal client and removeAll receiver with small host dependencies.

No Android build or personal-phone instrumentation is involved. Pool/HAL doubles
model ownership and record the exact IDs submitted, without changing enrollments.
"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROM = Path(os.environ.get("ROM", "/home/loukious/Android/custom-rom"))
SOURCE = ROM / "frameworks/base/services/core/java/com/android/server/biometrics/sensors/fingerprint"
PACKAGE = "com.android.server.biometrics.sensors.fingerprint.aidl"


STUBS = {
    "android.annotation.NonNull": "public @interface NonNull {}",
    "android.annotation.Nullable": "public @interface Nullable {}",
    "android.content.Context": "public class Context {}",
    "android.os.IBinder": "public interface IBinder {}",
    "android.os.RemoteException": "public class RemoteException extends Exception {}",
    "android.util.Slog": "public class Slog { public static void e(String t,String s,Throwable e) {} public static void w(String t,String s) {} public static void d(String t,String s) {} }",
    "android.hardware.fingerprint.Fingerprint": "public record Fingerprint(int id) { public int getBiometricId() { return id; } }",
    "android.hardware.fingerprint.FingerprintServiceReceiver": "public class FingerprintServiceReceiver { public void onError(int e,int v) throws android.os.RemoteException {} public void onRemoved(Fingerprint f,int r) throws android.os.RemoteException {} }",
    "android.hardware.biometrics.BiometricsProtoEnums": "public class BiometricsProtoEnums { public static final int UNENROLL_REASON_DANGLING_HAL=5; }",
    "android.hardware.biometrics.BiometricConstants": "public class BiometricConstants { public static final int BIOMETRIC_ERROR_UNABLE_TO_PROCESS=2; }",
    "com.android.server.biometrics.log.BiometricContext": "public class BiometricContext {}",
    "com.android.server.biometrics.log.BiometricLogger": "public class BiometricLogger {}",
    "com.android.server.biometrics.sensors.BiometricUtils": "public interface BiometricUtils<T> {}",
    "com.android.server.biometrics.sensors.ClientMonitorCallbackConverter": "public class ClientMonitorCallbackConverter { public int errors; public void onError(int s,int c,int e,int v) throws android.os.RemoteException { errors++; } }",
    "com.android.server.biometrics.sensors.RemovalClient": """
public abstract class RemovalClient<T,D> {
 public interface Callback { void onClientFinished(Object c,boolean success); }
 protected Callback mCallback;
 private android.content.Context context;
 private java.util.function.Supplier<D> daemon;
 private ClientMonitorCallbackConverter listener;
 private int user,sensor;
 public RemovalClient(android.content.Context c,java.util.function.Supplier<D> d,
 android.os.IBinder t,ClientMonitorCallbackConverter l,int u,String o,BiometricUtils<T> utils,
 int s,com.android.server.biometrics.log.BiometricLogger logger,
 com.android.server.biometrics.log.BiometricContext bc,java.util.Map<Integer,Long> ids,int reason) {
 context=c; daemon=d; listener=l; user=u; sensor=s;
 }
 protected abstract void startHalOperation();
 public void start(Callback cb) { mCallback=cb; startHalOperation(); }
 protected android.content.Context getContext() { return context; }
 protected int getTargetUserId() { return user; }
 protected int getSensorId() { return sensor; }
 protected int getCookie() { return 0; }
 protected ClientMonitorCallbackConverter getListener() { return listener; }
 protected D getFreshDaemon() { return daemon.get(); }
}
""",
    "com.android.server.biometrics.sensors.fingerprint.SecureSpaceFingerprintPool": """
public class SecureSpaceFingerprintPool {
 public static boolean shared=true, unreadable=false;
 public static java.util.Map<Integer,java.util.List<Integer>> templates;
 public static boolean isSharedUser(android.content.Context c,int u) { return shared; }
 public static boolean hasUnreadableMetadata(android.content.Context c,int s) { return unreadable; }
 public static java.util.List<android.hardware.fingerprint.Fingerprint> allTemplates(android.content.Context c,int s) {
  return templates.values().stream().flatMap(java.util.List::stream)
   .map(android.hardware.fingerprint.Fingerprint::new).toList();
 }
 public static boolean ownsUniqueTemplate(android.content.Context c,int s,int u,int id) {
  return templates.getOrDefault(u,java.util.List.of()).contains(id) &&
   templates.values().stream().flatMap(java.util.List::stream).filter(i -> i==id).count()==1;
 }
}
""",
    PACKAGE + ".AidlSession": """
public class AidlSession {
 public static class Session {
  public int[] removed;
  public void removeEnrollments(int[] ids) throws android.os.RemoteException { removed=ids.clone(); }
 }
 public Session session=new Session();
 public Session getSession() { return session; }
}
""",
}

CLIENT_HARNESS = """
import android.content.Context;
import com.android.server.biometrics.sensors.ClientMonitorCallbackConverter;
import com.android.server.biometrics.sensors.fingerprint.SecureSpaceFingerprintPool;
import java.util.*;
public class RemovalHarness {
 static final int OWNER=0xe98ab671, FOREIGN=0xf0bdf228;
 static void check(boolean b,String message) { if (!b) throw new AssertionError(message); }
 static void run(int[] ids,boolean cleanup,boolean allowed) {
  var daemon=new AidlSession();
  var listener=new ClientMonitorCallbackConverter();
  var client=new FingerprintRemovalClient(new Context(),() -> daemon,null,listener,ids,0,
   "android",null,0,null,null,new HashMap<>(),cleanup?5:0);
  client.start((c,success) -> check(!success,"rejection reported success"));
  check((daemon.session.removed!=null)==allowed,"wrong HAL decision for "+Arrays.toString(ids));
  if (allowed) {
   check(Arrays.equals(ids,daemon.session.removed),"HAL IDs changed");
   check(listener.errors==0,"allowed removal reported error");
  } else check(listener.errors==1,"rejection must notify caller");
 }
 public static void main(String[] args) {
  SecureSpaceFingerprintPool.templates=Map.of(0,List.of(OWNER,7,Integer.MIN_VALUE),11,List.of(FOREIGN));
  run(new int[]{OWNER},false,true);
  run(new int[]{7},false,true);
  run(new int[]{Integer.MIN_VALUE},false,true);
  run(new int[]{0},false,false);
  run(new int[]{FOREIGN},false,false);
  run(new int[]{OWNER,FOREIGN},false,false);
  run(new int[]{OWNER,0},false,false);
  run(new int[]{OWNER},true,false);
  run(new int[]{0x80000001},true,true);
  SecureSpaceFingerprintPool.unreadable=true;
  run(new int[]{OWNER},false,false);
  run(new int[]{0x80000001},true,false);
  SecureSpaceFingerprintPool.unreadable=false;
  SecureSpaceFingerprintPool.templates=Map.of(0,List.of(OWNER),11,List.of(OWNER));
  run(new int[]{OWNER},false,false);
  System.out.println("PASS 12 native-ID, ownership, atomic-request and metadata cases");
 }
}
"""

RECEIVER_HARNESS = """
import android.os.RemoteException;
import android.hardware.fingerprint.*;
import android.util.Slog;
import java.util.*;
public class ReceiverHarness {
 static final String TAG="test";
 int sensors;
 static class Context { String getOpPackageName() { return "android"; } }
 Context getContext() { return new Context(); }
 List<Integer> getSensorPropertiesInternal(String name) { return Collections.nCopies(sensors,0); }
 FingerprintServiceReceiver create(FingerprintServiceReceiver receiver) {
  __ACTUAL_RECEIVER__
  return internalReceiver;
 }
 static class Recorder extends FingerprintServiceReceiver {
  int errors,successes;
  public void onError(int e,int v) { if(e!=2||v!=99)throw new AssertionError(); errors++; }
  public void onRemoved(Fingerprint fp,int r) { if(fp!=null||r!=0)throw new AssertionError(); successes++; }
 }
 static void check(boolean b) { if(!b)throw new AssertionError(); }
 public static void main(String[] args) throws Exception {
  var harness=new ReceiverHarness(); harness.sensors=2;
  var record=new Recorder(); var cb=harness.create(record);
  cb.onRemoved(new Fingerprint(7),1); check(record.successes==0);
  cb.onRemoved(null,0); check(record.successes==0);
  cb.onRemoved(null,0); check(record.successes==1);
  cb.onRemoved(null,0); cb.onError(2,99); check(record.successes==1&&record.errors==0);
  record=new Recorder(); cb=harness.create(record);
  cb.onRemoved(null,0); cb.onError(2,99); check(record.errors==1&&record.successes==0);
  cb.onError(2,99); cb.onRemoved(null,0); check(record.errors==1&&record.successes==0);
  System.out.println("PASS multi-sensor completion, error forwarding and terminal callback cases");
 }
}
"""


class FingerprintRemovalRegression(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not SOURCE.is_dir():
            raise unittest.SkipTest("Set ROM to a patched Android source tree")
        cls.javac = shutil.which("javac")
        cls.java = shutil.which("java")
        if not cls.javac or not cls.java:
            raise unittest.SkipTest("JDK required for real Java source execution")

    def execute(self, client_source=None, receiver_source=None):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            files = []
            sources = dict(STUBS)
            sources[PACKAGE + ".FingerprintRemovalClient"] = client_source or (SOURCE / "aidl/FingerprintRemovalClient.java").read_text()
            sources[PACKAGE + ".RemovalHarness"] = CLIENT_HARNESS
            if receiver_source is not None:
                sources[PACKAGE + ".ReceiverHarness"] = RECEIVER_HARNESS.replace("__ACTUAL_RECEIVER__", receiver_source)
            for name, body in sources.items():
                path = root / (name.replace(".", "/") + ".java")
                path.parent.mkdir(parents=True, exist_ok=True)
                # The production file already carries its package declaration.
                if name != PACKAGE + ".FingerprintRemovalClient":
                    body = "package " + name.rsplit(".", 1)[0] + ";\n" + body
                path.write_text(body)
                files.append(str(path))
            compiled = subprocess.run([self.javac, "-J-Xmx256m", "-d", str(root), *files], capture_output=True, text=True, timeout=60)
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            main = "ReceiverHarness" if receiver_source is not None else "RemovalHarness"
            return subprocess.run([self.java, "-Xmx128m", "-cp", str(root), PACKAGE + "." + main], capture_output=True, text=True, timeout=20)

    def test_real_client_accepts_high_bit_ids_without_weakening_ownership(self):
        result = self.execute()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_original_positive_only_check_reproduces_phone_failure(self):
        source = (SOURCE / "aidl/FingerprintRemovalClient.java").read_text()
        self.assertIn("boolean allowed = id != 0", source)
        result = self.execute(source.replace("boolean allowed = id != 0", "boolean allowed = id > 0"))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("wrong HAL decision for [-376785295]", result.stderr)

    @staticmethod
    def receiver_source():
        source = (SOURCE / "FingerprintService.java").read_text()
        start = source.index("final FingerprintServiceReceiver internalReceiver = new FingerprintServiceReceiver() {")
        end = source.index("\n            };", start) + len("\n            };")
        return source[start:end]

    def test_real_remove_all_receiver_forwards_errors_and_completes_once(self):
        result = self.execute(receiver_source=self.receiver_source())
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_receiver_without_error_forwarding_reproduces_failure(self):
        source = self.receiver_source()
        start = source.index("                @Override\n                public synchronized void onError")
        end = source.index("                @Override\n                public synchronized void onRemoved", start)
        # Restore the old missing error override while retaining the other fixed guards.
        result = self.execute(receiver_source=source[:start] + source[end:])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("AssertionError", result.stderr)


if __name__ == "__main__":
    unittest.main()
