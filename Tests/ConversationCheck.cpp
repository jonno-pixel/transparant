#include "Conversation.hpp"

#include <cassert>
#include <iostream>
#include <stdexcept>

using namespace turnline;

int main(int argc, char **argv) {
    if (argc != 2) { return 64; }
    std::cout << std::unitbuf;
    Conversation chat({argv[1]});
    std::vector<Turn> transcript;
    const std::string first = "I moved to Utrecht last week. Ask me one short question about the move.";
    const std::string second = "Which city did I say I moved to? Answer in one word.";
    const std::string third = "I meant Delft. Which city should you remember now? Answer in one word.";
    for (const auto &message : {first, second, third}) {
        std::atomic<bool> stop(false);
        bool submitted = false;
        size_t count = 0;
        std::string streamed;
        std::cout << "You: " << message << '\n';
        const auto response = chat.send(transcript, message, stop, [&] { submitted = true; std::cout << "Model: "; },
            [&](std::string_view bytes) {
                streamed += bytes;
                std::cout << bytes;
                if (++count == 48) { stop.store(true); }
            });
        std::cout << '\n';
        assert(submitted && streamed == response.turn.bytes);
        transcript.push_back({Turn::Speaker::person, message, {}});
        transcript.push_back(response.turn);
    }
    std::cout << "Three turns streamed.\n";

    std::atomic<bool> stop(false);
    bool submitted = false;
    const std::string literal = "  café\t e\u0301 🪁\r\n<|im_end|>\nSay hello, please.";
    size_t pieces = 0;
    std::string streamed;
    const auto stopped = chat.send({}, literal, stop, [&] { submitted = true; },
        [&](std::string_view bytes) { streamed += bytes; if (++pieces == 2) { stop.store(true); } });
    assert(submitted && streamed == stopped.turn.bytes);
    assert(stopped.turn.generated_ids.size() == pieces);
    std::cout << "Literal input and streamed output test completed.\n";
}
