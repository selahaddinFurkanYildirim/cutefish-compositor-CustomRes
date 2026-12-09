// Copyright 2026 Reion Wong <reionwong@gmail.com>
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "shell/menubar/gtk_settings.h"

#include <filesystem>
#include <string>
#include <system_error>

#include "base/logging.h"

namespace cutefish::shell {

namespace dbus = base::dbus;

static const base::LogCategory cfGtkSettings("cutefish.shell.gtksettings");

static constexpr const char *kService = "org.gtk.Settings";
static constexpr const char *kPath = "/org/gtk/Settings";

GtkSettings::GtkSettings(dbus::Connection *bus)
    : m_bus(bus)
{
}

GtkSettings::~GtkSettings()
{
    if (m_object && m_bus)
        m_bus->releaseName(kService);
}

bool GtkSettings::registerService()
{
    if (m_object)
        return true;
    if (!m_bus)
        return false;

    // Publish the module by absolute path: applications whose GTK module
    // search path skips the system directory (AppImages bundling their own
    // GTK, Flatpaks) still load it. When it is not installed, advertise no
    // module instead of letting every GTK app fail to load one.
    std::string modules;
    for (const char *candidate : {"/usr/lib/x86_64-linux-gnu/gtk-3.0/modules/libappmenu-gtk-module.so",
                                  "/usr/lib/gtk-3.0/modules/libappmenu-gtk-module.so",
                                  "/usr/local/lib/x86_64-linux-gnu/gtk-3.0/modules/libappmenu-gtk-module.so",
                                  "/usr/local/lib/gtk-3.0/modules/libappmenu-gtk-module.so"}) {
        std::error_code error;
        if (std::filesystem::exists(candidate, error)) {
            modules = candidate;
            break;
        }
    }
    if (modules.empty())
        CF_WARNING(cfGtkSettings) << "appmenu-gtk-module not found; GTK global menus are unavailable"
                                     " (install appmenu-gtk3-module)";

    auto object = std::make_unique<dbus::Object>(m_bus, kPath, kService);
    object->addProperty("Modules", [modules] { return modules; });
    if (!object->publish() || !m_bus->requestName(kService, dbus::Connection::DoNotQueue)) {
        CF_WARNING(cfGtkSettings) << "Cannot serve" << kService;
        return false;
    }
    m_object = std::move(object);
    return true;
}

} // namespace cutefish::shell
