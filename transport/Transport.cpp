// SPDX-License-Identifier: AGPL-3.0-or-later
//
// What the transports share, and the tcp transport. The pty and serial transports are in
// TransportPosix.cpp, the pipe and serial transports for Windows in TransportWindows.cpp.
#include "Sockets.h"

#include "TransportBackends.h"

#include <algorithm>
#include <cerrno>
#include <cstdlib>
#include <thread>

namespace kickem
{
    namespace
    {
        std::string gaiText( int Code )
        {
#if defined( _WIN32 )
            return net::errorText( Code ); // gai_strerror is not thread-safe there
#else
            return ::gai_strerror( Code );
#endif
        }

        /// Writes everything to a non-blocking socket, waiting while it is full (up to 2 s per
        /// stall). The caller logs errno, which Winsock does not set.
        bool writeSocket( int Fd, const std::uint8_t* Data, std::size_t Size )
        {
            while( Size > 0 )
            {
                const int n = net::transmit( Fd, Data, Size );
                if( n > 0 )
                {
                    Data += n;
                    Size -= (std::size_t)n;
                    continue;
                }
                const int e = net::lastError();
                if( n < 0 && net::interrupted( e ) )
                    continue;
                if( n < 0 && net::wouldBlock( e ) )
                {
                    if( net::waitReady( Fd, true, 2000 ) == 1 )
                        continue;
                    errno = ETIMEDOUT;
                    return false;
                }
#if defined( _WIN32 )
                errno = ECONNRESET;
#endif
                return false;
            }
            return true;
        }

        //==========================================================================================
        /// A TCP client, for QEMU's -serial tcp:HOST:PORT,server (faithful mode). Retries the
        /// connection for up to 30 s, so it may start before the VM.
        class TcpTransport : public Transport
        {
        public:
            TcpTransport( std::string Host, std::string Port )
                : host( std::move( Host ) ), port( std::move( Port ) ) {}
            ~TcpTransport() override { close(); }

            bool open( std::string& Error ) override
            {
                net::startup();
                const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds( 30 );
                for( ;; )
                {
                    addrinfo hints{}, *res = nullptr;
                    hints.ai_family   = AF_UNSPEC;
                    hints.ai_socktype = SOCK_STREAM;
                    if( const int g = ::getaddrinfo( host.c_str(), port.c_str(), &hints, &res ); g != 0 )
                        return Error = "getaddrinfo " + host + ":" + port + ": " + gaiText( g ), false;
                    for( auto* ai = res; ai != nullptr && fd < 0; ai = ai->ai_next )
                    {
                        fd = net::openSocket( ai->ai_family, ai->ai_socktype, ai->ai_protocol );
                        if( fd >= 0 && ::connect( fd, ai->ai_addr, (socklen_t)ai->ai_addrlen ) != 0 )
                        {
                            Error = "connect " + host + ":" + port + ": " + net::errorText( net::lastError() );
                            net::closeSocket( fd );
                            fd = -1;
                        }
                    }
                    ::freeaddrinfo( res );
                    if( fd >= 0 )
                        break;
                    if( std::chrono::steady_clock::now() > deadline )
                        return false;
                    std::this_thread::sleep_for( std::chrono::milliseconds( 500 ) );
                }
                int one = 1;
                ::setsockopt( fd, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>( &one ), sizeof( one ) );
                net::setNonBlocking( fd );
                return true;
            }

            void close() override
            {
                if( fd >= 0 )
                    net::closeSocket( fd );
                fd = -1;
            }

            int read( std::uint8_t* Data, std::size_t Size, int TimeoutMs ) override
            {
                if( fd < 0 )
                    return -1;
                const int r = net::waitReady( fd, false, TimeoutMs );
                if( r <= 0 )
                    return r;
                const auto n = net::receive( fd, Data, Size );
                if( n > 0 )
                    return n;
                if( const int e = net::lastError(); n < 0 && ( net::wouldBlock( e ) || net::interrupted( e ) ) )
                    return 0;
                return -1; // closed by the other end
            }

            std::string peer() const override { return "tcp:" + host + ":" + port; }
            const char* verb() const override { return "connected to"; }

        protected:
            bool writeAll( const std::uint8_t* Data, std::size_t Size ) override { return fd >= 0 && writeSocket( fd, Data, Size ); }

        private:
            std::string host, port;
            int         fd{ -1 };
        };

    } // namespace

    //==============================================================================================
    std::chrono::microseconds Transport::wireTime( std::size_t Size ) const
    {
        if( baud <= 0 )
            return std::chrono::microseconds( 0 );
        return std::chrono::microseconds( (long long)Size * 10 * 1000000LL / baud ); // 8N1: 10 bits a byte
    }

    bool Transport::write( const std::uint8_t* Data, std::size_t Size )
    {
        if( baud > 0 )
        {
            // The frame starts when the previous one has left the UART, and occupies the line for
            // its wire time.
            const auto now = std::chrono::steady_clock::now();
            if( nextFree > now )
                std::this_thread::sleep_until( nextFree );
            nextFree = std::max( now, nextFree ) + wireTime( Size );
        }
        return writeAll( Data, Size );
    }

    std::unique_ptr<Transport> makeTransport( const std::string& Spec, int ThrottleBaud, std::string& Error )
    {
        std::unique_ptr<Transport> t;
        if( Spec == "pty" || Spec.rfind( "pty:", 0 ) == 0 )
            t = makeLocalTransport( "pty", Spec.size() > 4 ? Spec.substr( 4 ) : std::string(), Error );
        else if( Spec == "pipe" || Spec.rfind( "pipe:", 0 ) == 0 )
            t = makeLocalTransport( "pipe", Spec.size() > 5 ? Spec.substr( 5 ) : std::string(), Error );
        else if( Spec.rfind( "tcp:", 0 ) == 0 )
        {
            const auto rest  = Spec.substr( 4 );
            const auto colon = rest.rfind( ':' );
            if( colon == std::string::npos || colon == 0 || colon + 1 == rest.size() )
                return Error = "expected tcp:<host>:<port>, not " + Spec, nullptr;
            t = std::make_unique<TcpTransport>( rest.substr( 0, colon ), rest.substr( colon + 1 ) );
        }
        else if( Spec.rfind( "serial:", 0 ) == 0 )
        {
            auto       dev  = Spec.substr( 7 );
            int        baud = 230400;
            const auto at   = dev.rfind( '@' );
            if( at != std::string::npos )
            {
                baud = std::atoi( dev.c_str() + at + 1 );
                dev  = dev.substr( 0, at );
            }
            if( dev.empty() )
                return Error = "expected serial:<device>[@<baud>], not " + Spec, nullptr;
            t = makeSerialTransport( dev, baud );
        }
        else
            return Error = "unknown transport '" + Spec + "' (pty[:<link>], pipe[:<name>], tcp:<host>:<port>, serial:<device>[@<baud>])", nullptr;
        if( t == nullptr )
            return nullptr;
        t->setThrottle( ThrottleBaud );
        return t;
    }
} // namespace kickem
