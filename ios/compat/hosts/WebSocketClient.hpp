// Replaces upstream's class of this name. That one waits without an end for a printer that says nothing, and cannot be
// canceled.
#pragma once

#include <operation.hpp>

#include <boost/asio/connect.hpp>
#include <boost/asio/io_context.hpp>
#include <boost/asio/ip/tcp.hpp>
#include <boost/beast/core.hpp>
#include <boost/beast/websocket.hpp>

#include <chrono>
#include <stdexcept>
#include <string>

class WebSocketClient
{
public:
    ~WebSocketClient()
    {
        if (!m_connected)
            return;
        try {
            run(2, [&](auto &&handler) { m_socket.async_close(boost::beast::websocket::close_code::normal, handler); });
        } catch (const std::exception &) { // the connection is over either way
        }
    }

    void connect(const std::string &host, const std::string &port, const std::string &path)
    {
        namespace beast = boost::beast;
        const auto addresses = m_resolver.resolve(host, hosts::Operation::port(port));
        run(10, [&](auto &&handler) { boost::asio::async_connect(m_socket.next_layer(), addresses, handler); });
        m_socket.set_option(beast::websocket::stream_base::decorator([](beast::websocket::request_type &request) {
            request.set(beast::http::field::user_agent, "ElegooSlicer"); // as upstream does
        }));
        run(10, [&](auto &&handler) { m_socket.async_handshake(host, path, handler); });
        m_connected = true;
    }

    void send(const std::string &message)
    {
        run(10, [&](auto &&handler) { m_socket.async_write(boost::asio::buffer(message), handler); });
    }

    std::string receive()
    {
        boost::beast::flat_buffer buffer;
        run(20, [&](auto &&handler) { m_socket.async_read(buffer, handler); });
        return boost::beast::buffers_to_string(buffer.data());
    }

private:
    template<class Start> void run(double seconds, Start &&start)
    {
        boost::system::error_code result;
        bool                      done = false;
        start([&](boost::system::error_code error, auto &&...) {
            result = error;
            done   = true;
        });
        m_context.restart();
        const auto end      = std::chrono::steady_clock::now() + std::chrono::milliseconds(int(1000 * hosts::Operation::scaled(seconds)));
        bool       canceled = false;
        while (!done && std::chrono::steady_clock::now() < end && !(canceled = hosts::Operation::is_canceled()))
            m_context.run_one_for(std::chrono::milliseconds(50));
        if (!done) {
            // The handler refers to this function's variables, so it has to run before the end.
            m_connected = false;
            boost::system::error_code ignored;
            m_socket.next_layer().close(ignored);
            m_context.restart();
            while (!done && m_context.run_one() != 0) {}
            throw std::runtime_error(canceled ? "Canceled." : "The printer does not answer.");
        }
        if (result)
            throw boost::system::system_error(result);
    }

    boost::asio::io_context                                      m_context;
    boost::asio::ip::tcp::resolver                               m_resolver{m_context};
    boost::beast::websocket::stream<boost::asio::ip::tcp::socket> m_socket{m_context};
    bool                                                         m_connected = false;
};
