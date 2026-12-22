package com.gochi.kensaku.testviewer;

import android.app.Activity;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.util.Log;
import java.io.InputStream;

/**
 * Stands in for a PDF app. It runs under its own uid, so reading the file only
 * works if Kensaku sent a content:// URI together with a read grant.
 */
public class ViewActivity extends Activity {
    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        Uri uri = getIntent().getData();
        try (InputStream in = getContentResolver().openInputStream(uri);
                Cursor cursor = getContentResolver().query(uri, null, null, null, null)) {
            byte[] head = new byte[8];
            int read = in.read(head);
            cursor.moveToFirst();
            String name = cursor.getString(cursor.getColumnIndexOrThrow("_display_name"));
            Log.i("KensakuViewer", "read type=" + getIntent().getType()
                    + " head=" + new String(head, 0, read, "US-ASCII") + " name=" + name);
        } catch (Exception e) {
            Log.i("KensakuViewer", "error " + e);
        }
    }
}
