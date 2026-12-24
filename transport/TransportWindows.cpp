// SPDX-License-Identifier: AGPL-3.0-or-later
//
// pipe, tcp and serial transports for Windows 10 and 11. The named pipe takes the place of the
// pseudo-terminal: the panel owns the server end, and the app opens \\.\pipe\<name> with
// CreateFile like a COM port. See transport/README.md.
#include "Sockets.h"

#include "TransportBackends.h"

#include <atomic>
#include <cerrno>
#include <chrono>
#include <thread>

namespace kickem
{
    namespace
    {
        std::string winErr( const std::string& What, DWORD Error ) { return What + ": " + net::errorText( (int)Error ); }

        /// An overlapped operation's event and OVERLAPPED.
        struct Overlapped
        {
            Overlapped() { event = ::CreateEventW( nullptr, TRUE, FALSE, nullptr ); }
            ~Overlapped()
            {
                if( event != nullptr )
                    ::CloseHandle( event );
            }
            Overlapped( const Overlapped& ) = delete;
            Overlapped& operator=( const Overlapped& ) = delete;

            OVERLAPPED* reset()
            {
                ::ResetEvent( event );
                ov        = OVERLAPPED{};
                ov.hEvent = event;
                return &ov;
            }

            HANDLE     event{ nullptr };
            OVERLAPPED ov{};
        };

        /// Reads what is available, waiting up to TimeoutMs. Returns the byte count, 0 on timeout,
        /// -1 on an error, which is left in Error.
        int readHandle( HANDLE H, Overlapped& Op, std::uint8_t* Data, std::size_t Size, int TimeoutMs, DWORD& Error )
        {
            DWORD n = 0;
            Error   = ERROR_SUCCESS;
            if( !::ReadFile( H, Data, (DWORD)Size, nullptr, Op.reset() ) )
            {
                Error = ::GetLastError();
                if( Error != ERROR_IO_PENDING )
                    return -1;
                if( ::WaitForSingleObject( Op.event, TimeoutMs < 0 ? INFINITE : (DWORD)TimeoutMs ) != WAIT_OBJECT_0 )
                    ::CancelIoEx( H, &Op.ov ); // it may still complete: GetOverlappedResult says
            }
            if( ::GetOverlappedResult( H, &Op.ov, &n, TRUE ) )
            {
                Error = ERROR_SUCCESS;
                return (int)n;
            }
            Error = ::GetLastError();
            return Error == ERROR_OPERATION_ABORTED ? 0 : -1;
        }

        /// Writes everything, waiting up to 2 s per stall.
        bool writeHandle( HANDLE H, Overlapped& Op, const std::uint8_t* Data, std::size_t Size, DWORD& Error )
        {
            Error = ERROR_SUCCESS;
            while( Size > 0 )
            {
                DWORD n = 0;
                if( !::WriteFile( H, Data, (DWORD)Size, nullptr, Op.reset() ) )
                {
                    Error = ::GetLastError();
                    if( Error != ERROR_IO_PENDING )
                        return false;
                    if( ::WaitForSingleObject( Op.event, 2000 ) != WAIT_OBJECT_0 )
                        ::CancelIoEx( H, &Op.ov );
                }
                if( !::GetOverlappedResult( H, &Op.ov, &n, TRUE ) )
                {
                    Error = ::GetLastError();
                    if( Error == ERROR_OPERATION_ABORTED )
                        errno = ETIMEDOUT;
                    return false;
                }
                Data += n;
                Size -= n;
            }
            return true;
        }

        //==========================================================================================
        /// The server end of a named pipe, for one client on this computer. When the app closes or
        /// restarts, the pipe waits for the next client, as the pseudo-terminal does. Bytes written
        /// while no client is connected are dropped: the app discards what arrived before it opened
        /// its port (tcflush on POSIX), so nothing it would have seen is lost.
        class PipeTransport : public Transport
        {
        public:
            explicit PipeTransport( std::string Name )
            {
                const std::string prefix = "\\\\.\\pipe\\";
                if( Name.empty() )
                    Name = "kickem-" + std::to_string( ::GetCurrentProcessId() );
                path = Name.rfind( prefix, 0 ) == 0 ? Name : prefix + Name;
            }
            ~PipeTransport() override { close(); }

            bool open( std::string& Error ) override
            {
                close();
                pipe = ::CreateNamedPipeA( path.c_str(), PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED | FILE_FLAG_FIRST_PIPE_INSTANCE,
                                           PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS, 1, 65536, 65536, 0, nullptr );
                if( pipe == INVALID_HANDLE_VALUE )
                    return Error = winErr( "CreateNamedPipe " + path, ::GetLastError() ), false;
                return true;
            }

            void close() override
            {
                if( pipe == INVALID_HANDLE_VALUE )
                    return;
                if( connecting )
                {
                    DWORD n = 0;
                    ::CancelIoEx( pipe, &connectOp.ov );
                    ::GetOverlappedResult( pipe, &connectOp.ov, &n, TRUE );
                }
                ::CloseHandle( pipe );
                pipe       = INVALID_HANDLE_VALUE;
                connecting = false;
                connected  = false;
            }

            int read( std::uint8_t* Data, std::size_t Size, int TimeoutMs ) override
            {
                if( pipe == INVALID_HANDLE_VALUE )
                    return -1;
                if( !connected && !waitForClient( TimeoutMs ) )
                    return 0;
                DWORD     e = 0;
                const int n = readHandle( pipe, readOp, Data, Size, TimeoutMs, e );
                if( n >= 0 )
                    return n;
                // The app closed its end. Not fatal: it may open the pipe again.
                connected = false;
                ::DisconnectNamedPipe( pipe );
                return 0;
            }

            std::string peer() const override { return path; }
            const char* verb() const override { return "listening on"; }

        protected:
            bool writeAll( const std::uint8_t* Data, std::size_t Size ) override
            {
                if( pipe == INVALID_HANDLE_VALUE )
                    return false;
                if( !connected )
                    return true;
                DWORD e = 0;
                if( writeHandle( pipe, writeOp, Data, Size, e ) )
                    return true;
                // The client left between two reads: the next read() waits for a new one.
                return e == ERROR_NO_DATA || e == ERROR_BROKEN_PIPE || e == ERROR_PIPE_NOT_CONNECTED;
            }

        private:
            bool waitForClient( int TimeoutMs )
            {
                if( !connecting )
                {
                    if( ::ConnectNamedPipe( pipe, connectOp.reset() ) )
                        return connected = true;
                    const DWORD e = ::GetLastError();
                    if( e == ERROR_PIPE_CONNECTED )
                        return connected = true;
                    if( e != ERROR_IO_PENDING )
                    {
                        ::DisconnectNamedPipe( pipe ); // ERROR_NO_DATA: a client came and went
                        std::this_thread::sleep_for( std::chrono::milliseconds( 20 ) );
                        return false;
                    }
                    connecting = true;
                }
                if( ::WaitForSingleObject( connectOp.event, TimeoutMs < 0 ? INFINITE : (DWORD)TimeoutMs ) != WAIT_OBJECT_0 )
                    return false;
                DWORD n    = 0;
                connecting = false;
                connected  = ::GetOverlappedResult( pipe, &connectOp.ov, &n, FALSE ) != 0;
                if( !connected )
                    ::DisconnectNamedPipe( pipe );
                return connected;
            }

            std::string       path;
            HANDLE            pipe{ INVALID_HANDLE_VALUE };
            Overlapped        connectOp, readOp, writeOp;
            bool              connecting{ false }; // reader thread
            std::atomic<bool> connected{ false };
        };

        //==========================================================================================
        /// A real serial port (COM3, \\.\COM12), 8N1, no flow control.
        class SerialTransport : public Transport
        {
        public:
            SerialTransport( std::string Device, int Baud )
                : device( std::move( Device ) ), baud( Baud ) {}
            ~SerialTransport() override { close(); }

            bool open( std::string& Error ) override
            {
                close();
                // Ports above COM9 need the \\.\ prefix; it is valid for all of them.
                const std::string path = device.rfind( "\\\\", 0 ) == 0 ? device : "\\\\.\\" + device;
                port = ::CreateFileA( path.c_str(), GENERIC_READ | GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, FILE_FLAG_OVERLAPPED, nullptr );
                if( port == INVALID_HANDLE_VALUE )
                    return Error = winErr( "open " + device, ::GetLastError() ), false;
                DCB dcb{};
                dcb.DCBlength = sizeof( dcb );
                if( !::GetCommState( port, &dcb ) )
                    return Error = winErr( device + " is not a serial port", ::GetLastError() ), close(), false;
                dcb.BaudRate        = (DWORD)baud;
                dcb.ByteSize        = 8;
                dcb.Parity          = NOPARITY;
                dcb.StopBits        = ONESTOPBIT;
                dcb.fBinary         = TRUE;
                dcb.fParity         = FALSE;
                dcb.fOutxCtsFlow    = FALSE;
                dcb.fOutxDsrFlow    = FALSE;
                dcb.fDsrSensitivity = FALSE;
                dcb.fDtrControl     = DTR_CONTROL_ENABLE;
                dcb.fRtsControl     = RTS_CONTROL_ENABLE;
                dcb.fOutX           = FALSE;
                dcb.fInX            = FALSE;
                dcb.fNull           = FALSE;
                dcb.fErrorChar      = FALSE;
                dcb.fAbortOnError   = FALSE;
                if( !::SetCommState( port, &dcb ) )
                    return Error = winErr( device + " at " + std::to_string( baud ) + " baud", ::GetLastError() ), close(), false;
                // A read returns as soon as there is something, or after a second with nothing.
                COMMTIMEOUTS t{};
                t.ReadIntervalTimeout        = MAXDWORD;
                t.ReadTotalTimeoutMultiplier = MAXDWORD;
                t.ReadTotalTimeoutConstant   = 1000;
                if( !::SetCommTimeouts( port, &t ) )
                    return Error = winErr( "SetCommTimeouts " + device, ::GetLastError() ), close(), false;
                ::PurgeComm( port, PURGE_RXCLEAR | PURGE_TXCLEAR );
                return true;
            }

            void close() override
            {
                if( port != INVALID_HANDLE_VALUE )
                    ::CloseHandle( port );
                port = INVALID_HANDLE_VALUE;
            }

            int read( std::uint8_t* Data, std::size_t Size, int TimeoutMs ) override
            {
                if( port == INVALID_HANDLE_VALUE )
                    return -1;
                DWORD e = 0;
                return readHandle( port, readOp, Data, Size, TimeoutMs, e ); // -1: unplugged
            }

            std::string peer() const override { return device + "@" + std::to_string( baud ); }
            const char* verb() const override { return "opened"; }

        protected:
            bool writeAll( const std::uint8_t* Data, std::size_t Size ) override
            {
                DWORD e = 0;
                return port != INVALID_HANDLE_VALUE && writeHandle( port, writeOp, Data, Size, e );
            }

        private:
            std::string device;
            int         baud;
            HANDLE      port{ INVALID_HANDLE_VALUE };
            Overlapped  readOp, writeOp;
        };
    } // namespace

    std::unique_ptr<Transport> makeLocalTransport( const std::string& Kind, const std::string& Name, std::string& Error )
    {
        if( Kind == "pipe" )
            return std::make_unique<PipeTransport>( Name );
        return Error = "Windows has no pseudo-terminals; use --transport pipe[:<name>]", nullptr;
    }

    std::unique_ptr<Transport> makeSerialTransport( const std::string& Device, int Baud )
    {
        return std::make_unique<SerialTransport>( Device, Baud );
    }
} // namespace kickem
