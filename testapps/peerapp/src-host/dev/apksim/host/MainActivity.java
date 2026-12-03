package dev.apksim.host;

import android.app.Activity;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.ServiceConnection;
import android.os.Bundle;
import android.os.IBinder;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

/**
 * Looks for its companion app and binds its service in onCreate, as an app that depends on one does, and again when
 * asked: "at start" is what the first line of the app saw, "later" what it sees once it has run a while.
 */
public class MainActivity extends Activity {
  private static final String COMPANION = "dev.apksim.quiet";
  private TextView connected;

  private String look(String when) {
    boolean installed;
    try {
      getPackageManager().getPackageInfo(COMPANION, 0);
      installed = true;
    } catch (Exception e) {
      installed = false;
    }
    boolean bound = bindService(new Intent(COMPANION + ".BIND").setPackage(COMPANION), new ServiceConnection() {
      @Override
      public void onServiceConnected(ComponentName name, IBinder service) {
        connected.setText(when + " connected: " + name.getShortClassName());
      }

      @Override
      public void onServiceDisconnected(ComponentName name) {}
    }, Context.BIND_AUTO_CREATE);
    return when + ": installed " + (installed ? "yes" : "no") + ", bind " + bound;
  }

  @Override
  protected void onCreate(Bundle state) {
    super.onCreate(state);
    LinearLayout l = new LinearLayout(this);
    l.setOrientation(LinearLayout.VERTICAL);
    l.setPadding(48, 160, 48, 48);
    TextView title = new TextView(this), start = new TextView(this), later = new TextView(this);
    title.setText("Host");
    title.setTextSize(28);
    connected = new TextView(this);
    Button again = new Button(this);
    again.setText("Again");
    for (TextView t : new TextView[] {start, later, connected}) t.setTextSize(16);
    l.addView(title);
    l.addView(start);
    l.addView(later);
    l.addView(connected);
    l.addView(again);
    setContentView(l);
    start.setText(look("at start"));
    again.setOnClickListener(v -> later.setText(look("later")));
  }
}
