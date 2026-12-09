// Copyright 2026 Reion Wong <reionwong@gmail.com>
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "shell/menubar/gtk_settings.h"

#include <string>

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
    const std::string modules = appMenuGtkModulePath();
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
