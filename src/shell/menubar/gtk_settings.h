// Copyright 2026 Reion Wong <reionwong@gmail.com>
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef CUTEFISH_SHELL_MENUBAR_GTK_SETTINGS_H_
#define CUTEFISH_SHELL_MENUBAR_GTK_SETTINGS_H_

#include <filesystem>
#include <memory>
#include <string>
#include <system_error>

#include "base/dbus.h"

namespace cutefish::shell {

// The appmenu-gtk-module shared object, by absolute path, or empty when it
// is not installed. Publishing the path (not the bare module name) also
// reaches applications whose GTK search path skips the system directory.
inline std::string appMenuGtkModulePath()
{
    static constexpr const char *candidates[] = {
            "/usr/lib/x86_64-linux-gnu/gtk-3.0/modules/libappmenu-gtk-module.so",
            "/usr/lib/gtk-3.0/modules/libappmenu-gtk-module.so",
            "/usr/local/lib/x86_64-linux-gnu/gtk-3.0/modules/libappmenu-gtk-module.so",
            "/usr/local/lib/gtk-3.0/modules/libappmenu-gtk-module.so"};
    for (const char *candidate : candidates) {
        std::error_code error;
        if (std::filesystem::exists(candidate, error))
            return candidate;
    }
    return {};
}

// org.gtk.Settings at /org/gtk/Settings, where GTK 3 on Wayland reads the
// modules it loads.
class GtkSettings
{
public:
    explicit GtkSettings(base::dbus::Connection *bus);
    ~GtkSettings();

    GtkSettings(const GtkSettings &) = delete;
    GtkSettings &operator=(const GtkSettings &) = delete;

    bool registerService();

private:
    base::dbus::Connection *m_bus;
    std::unique_ptr<base::dbus::Object> m_object;
};

} // namespace cutefish::shell

#endif // CUTEFISH_SHELL_MENUBAR_GTK_SETTINGS_H_
