package com.skena;

import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import org.gradle.api.DefaultTask;
import org.gradle.api.GradleException;
import org.gradle.api.file.RegularFileProperty;
import org.gradle.api.tasks.InputFile;
import org.gradle.api.tasks.OutputFile;
import org.gradle.api.tasks.TaskAction;

/** Menyalin libskena.so hasil build Zig ke jniLibs yang dikemas ke APK. */
public abstract class CopySkenaNativeLib extends DefaultTask {
    @InputFile
    public abstract RegularFileProperty getSource();

    @OutputFile
    public abstract RegularFileProperty getDestination();

    @TaskAction
    public void copy() {
        File src = getSource().get().getAsFile();
        File dst = getDestination().get().getAsFile();
        if (!src.isFile()) {
            throw new GradleException(
                    "libskena.so tidak ditemukan di " + src + ".\n"
                            + "Jalankan dulu: zig build -Dtarget=aarch64-linux-android");
        }
        try {
            Files.createDirectories(dst.toPath().getParent());
            Files.copy(src.toPath(), dst.toPath(), StandardCopyOption.REPLACE_EXISTING);
        } catch (IOException e) {
            throw new GradleException("Gagal menyalin " + src + " ke " + dst, e);
        }
    }
}
