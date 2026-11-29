#include "testing.h"

#include <cstring>

int main(int argc, char** argv)
{
    int run = 0;
    for (const auto& c : pwtest::cases()) {
        if (argc > 1 && std::strstr(c.name, argv[1]) == nullptr) continue;
        const int before = pwtest::failures();
        c.fn();
        run++;
        std::printf("%s %s\n", pwtest::failures() == before ? "ok  " : "FAIL", c.name);
    }
    std::printf("%d tests, %d checks, %d failures\n", run, pwtest::checks(), pwtest::failures());
    return pwtest::failures() == 0 && run > 0 ? 0 : 1;
}
