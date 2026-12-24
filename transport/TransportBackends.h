// SPDX-License-Identifier: AGPL-3.0-or-later
//
// What Transport.cpp needs from the platform's file: TransportPosix.cpp or TransportWindows.cpp.
#pragma once

#include "Transport.h"

namespace kickem
{
    /// The link to an app on this computer. Kind is "pty" (Name: the symlink to make, or empty) or
    /// "pipe" (Name: the pipe's name, or empty). nullptr, with Error set, for a kind this platform
    /// does not have.
    std::unique_ptr<Transport> makeLocalTransport( const std::string& Kind, const std::string& Name, std::string& Error );

    /// A real serial port, 8N1.
    std::unique_ptr<Transport> makeSerialTransport( const std::string& Device, int Baud );
} // namespace kickem
