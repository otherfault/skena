package com.skena;

import org.libsdl.app.SDLActivity;

/**
 * Entry point SDL untuk Android.
 *
 * SDL3 sudah di-link statis ke libskena.so hasil Zig, jadi hanya library itulah
 * yang perlu dimuat. SDLActivity akan memanggil SDL_main() dari library tersebut.
 */
public class MainActivity extends SDLActivity {
    @Override
    protected String[] getLibraries() {
        return new String[] { "skena" };
    }
}
