package dev.greenroom.viewsapp;

import android.app.Activity;
import android.app.AlertDialog;
import android.graphics.Color;
import android.os.Bundle;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.PopupMenu;
import android.widget.ScrollView;
import android.widget.TextView;

/** A View-based screen for Greenroom's inspector: a header with controls, a long list (several hundred views), a
 *  popup menu and a dialog (other windows), a view with transforms, and a button that keeps the list scrolling. */
public class MainActivity extends Activity {
    private boolean moving;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setId(R.id.root);
        root.setOnApplyWindowInsetsListener((v, ins) -> {
            v.setPadding(0, ins.getSystemWindowInsetTop(), 0, ins.getSystemWindowInsetBottom());
            return ins;
        });
        TextView title = new TextView(this);
        title.setText("Views App");
        title.setTextSize(22);
        title.setPadding(24, 16, 24, 16);
        root.addView(title);

        LinearLayout bar = new LinearLayout(this);
        bar.setOrientation(LinearLayout.HORIZONTAL);
        bar.setId(R.id.bar);
        Button menu = button("Menu", R.id.menu);
        menu.setOnClickListener(v -> {
            PopupMenu p = new PopupMenu(this, v);
            p.getMenu().add("Share");
            p.getMenu().add("Rename");
            p.getMenu().add("Delete");
            p.show();
        });
        Button dialog = button("Dialog", R.id.dialog);
        dialog.setOnClickListener(v -> new AlertDialog.Builder(this).setTitle("Discard draft?").setMessage("The draft is lost.")
                .setPositiveButton("Discard", null).setNegativeButton("Keep", null).show());
        Button scroll = button("Scroll", R.id.scroll);
        Button stop = button("Stop", R.id.stop);
        stop.setOnClickListener(v -> moving = false);
        bar.addView(menu); bar.addView(dialog); bar.addView(scroll); bar.addView(stop);
        root.addView(bar);

        CheckBox check = new CheckBox(this);
        check.setText("Remember me");
        check.setId(R.id.remember);
        root.addView(check);
        // Acts only on a long press, and a tap says it was not one: an agent's tap with ms holds it (#233).
        Button hold = button("Hold me", R.id.hold);
        hold.setOnClickListener(v -> hold.setText("Tapped, not held"));
        hold.setOnLongClickListener(v -> { hold.setText("Held"); return true; });
        root.addView(hold);
        EditText field = new EditText(this);
        field.setHint("Email");
        field.setId(R.id.email);
        root.addView(field);
        TextView turned = new TextView(this);
        turned.setText("Half-seen, turned");
        turned.setAlpha(0.5f);
        turned.setRotation(4f);
        turned.setTranslationX(24f);
        turned.setId(R.id.turned);
        root.addView(turned);
        // A small target with no label: an accessibility problem the pane reports.
        View dot = new View(this);
        dot.setBackgroundColor(Color.RED);
        dot.setClickable(true);
        dot.setOnClickListener(v -> {});
        dot.setId(R.id.dot);
        root.addView(dot, new LinearLayout.LayoutParams(40, 40));

        final ScrollView list = new ScrollView(this);
        list.setId(R.id.list);
        LinearLayout rows = new LinearLayout(this);
        rows.setOrientation(LinearLayout.VERTICAL);
        for (int i = 1; i <= 150; i++) {
            LinearLayout row = new LinearLayout(this);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.CENTER_VERTICAL);
            TextView t = new TextView(this);
            t.setText("Row " + i);
            t.setTextSize(18);
            t.setPadding(24, 16, 24, 16);
            row.addView(t, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
            Button go = new Button(this);
            go.setText("Open " + i);
            row.addView(go);
            rows.addView(row);
        }
        list.addView(rows);
        root.addView(list, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
        // Scrolls a few pixels every frame, back and forth, until pressed again: a moving screen that does not
        // depend on the animator duration scale.
        scroll.setOnClickListener(v -> {
            ((Button) v).setText("Scrolling");
            if (moving) return;
            moving = true;
            list.postOnAnimation(new Runnable() {
                int way = 6;
                @Override public void run() {
                    if (!moving) return;
                    int max = list.getChildAt(0).getHeight() - list.getHeight();
                    int y = list.getScrollY() + way;
                    if (y >= max || y <= 0) way = -way;
                    list.scrollTo(0, Math.max(0, Math.min(max, y)));
                    list.postOnAnimation(this);
                }
            });
        });
        setContentView(root);
    }

    private Button button(String text, int id) {
        Button b = new Button(this);
        b.setText(text);
        b.setId(id);
        return b;
    }
}
