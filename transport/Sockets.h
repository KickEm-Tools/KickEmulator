// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The few socket calls the panel uses, under one name on POSIX and Windows (Winsock). Include it
// before anything that includes <windows.h>, and only from .cpp files.
//
// Windows: a SOCKET is a kernel handle, whose significant bits fit in an int, so descriptors stay
// ints as on POSIX. AF_UNIX sockets need Windows 10 version 1803 or later.
#pragma once

#include <string>

#if defined( _WIN32 )
    #ifndef WIN32_LEAN_AND_MEAN
        #define WIN32_LEAN_AND_MEAN
    #endif
    #ifndef NOMINMAX
        #define NOMINMAX
    #endif
    #include <winsock2.h>
    #include <ws2tcpip.h>
    #include <afunix.h>
#else
    #include <cerrno>
    #include <cstring>

    #include <fcntl.h>
    #include <netdb.h>
    #include <netinet/in.h>
    #include <netinet/tcp.h>
    #include <poll.h>
    #include <sys/socket.h>
    #include <sys/un.h>
    #include <unistd.h>
#endif

namespace kickem
{
    namespace net
    {
#if defined( _WIN32 )
        constexpr int shutdownBoth = SD_BOTH;

        /// Starts Winsock once for the process.
        inline void startup()
        {
            static const int started = [] {
                WSADATA data{};
                return ::WSAStartup( MAKEWORD( 2, 2 ), &data );
            }();
            (void)started;
        }
        inline int openSocket( int Family, int Type, int Protocol )
        {
            startup();
            const SOCKET s = ::socket( Family, Type, Protocol );
            return s == INVALID_SOCKET ? -1 : (int)s;
        }
        inline void closeSocket( int Fd ) { ::closesocket( (SOCKET)Fd ); }
        inline int  receive( int Fd, void* Data, std::size_t Size ) { return ::recv( (SOCKET)Fd, static_cast<char*>( Data ), (int)Size, 0 ); }
        inline int  transmit( int Fd, const void* Data, std::size_t Size ) { return ::send( (SOCKET)Fd, static_cast<const char*>( Data ), (int)Size, 0 ); }
        inline int  lastError() { return ::WSAGetLastError(); }
        inline bool interrupted( int Error ) { return Error == WSAEINTR; }
        inline bool wouldBlock( int Error ) { return Error == WSAEWOULDBLOCK; }
        inline void setNonBlocking( int Fd )
        {
            u_long on = 1;
            ::ioctlsocket( (SOCKET)Fd, FIONBIO, &on );
        }
        inline std::string errorText( int Error )
        {
            char  text[256]{};
            DWORD n = ::FormatMessageA( FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, nullptr, (DWORD)Error,
                                        MAKELANGID( LANG_ENGLISH, SUBLANG_ENGLISH_US ), text, sizeof( text ) - 1, nullptr );
            while( n > 0 && ( text[n - 1] == '\n' || text[n - 1] == '\r' || text[n - 1] == '.' ) )
                text[--n] = 0;
            return n > 0 ? std::string( text ) : "error " + std::to_string( Error );
        }
        /// 1 = ready (or hung up), 0 = timeout, -1 = error.
        inline int waitReady( int Fd, bool Write, int TimeoutMs )
        {
            WSAPOLLFD p{ (SOCKET)Fd, (SHORT)( Write ? POLLOUT : POLLIN ), 0 };
            const int r = ::WSAPoll( &p, 1, TimeoutMs );
            return r < 0 ? -1 : ( r > 0 ? 1 : 0 );
        }
#else
        constexpr int shutdownBoth = SHUT_RDWR;

        inline void startup() {}
        inline int  openSocket( int Family, int Type, int Protocol ) { return ::socket( Family, Type, Protocol ); }
        inline void closeSocket( int Fd ) { ::close( Fd ); }
        inline int  receive( int Fd, void* Data, std::size_t Size ) { return (int)::recv( Fd, Data, Size, 0 ); }
        inline int  transmit( int Fd, const void* Data, std::size_t Size )
        {
    #ifdef MSG_NOSIGNAL
            return (int)::send( Fd, Data, Size, MSG_NOSIGNAL );
    #else
            return (int)::send( Fd, Data, Size, 0 ); // macOS: SO_NOSIGPIPE on the socket
    #endif
        }
        inline int         lastError() { return errno; }
        inline bool        interrupted( int Error ) { return Error == EINTR; }
        inline bool        wouldBlock( int Error ) { return Error == EAGAIN || Error == EWOULDBLOCK; }
        inline void        setNonBlocking( int Fd ) { ::fcntl( Fd, F_SETFL, ::fcntl( Fd, F_GETFL ) | O_NONBLOCK ); }
        inline std::string errorText( int Error ) { return std::strerror( Error ); }
        /// 1 = ready (or hung up), 0 = timeout, -1 = error.
        inline int waitReady( int Fd, bool Write, int TimeoutMs )
        {
            pollfd p{ Fd, (short)( Write ? POLLOUT : POLLIN ), 0 };
            const int r = ::poll( &p, 1, TimeoutMs );
            return r < 0 ? -1 : ( r > 0 ? 1 : 0 );
        }
#endif
    } // namespace net
} // namespace kickem
