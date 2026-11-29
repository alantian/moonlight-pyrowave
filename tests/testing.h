// Minimal self-registering test harness (no dependencies, C++17).
#pragma once

#include <cmath>
#include <cstdio>
#include <functional>
#include <string>
#include <vector>

namespace pwtest {
struct Case { const char* name; std::function<void()> fn; };
inline std::vector<Case>& cases() { static std::vector<Case> c; return c; }
inline int& failures() { static int f = 0; return f; }
inline int& checks() { static int c = 0; return c; }
struct Register { Register(const char* n, std::function<void()> f) { cases().push_back({n, std::move(f)}); } };
inline void fail(const char* file, int line, const std::string& what)
{
    failures()++;
    std::fprintf(stderr, "  FAIL %s:%d: %s\n", file, line, what.c_str());
}
} // namespace pwtest

#define PW_CAT2(a, b) a##b
#define PW_CAT(a, b) PW_CAT2(a, b)
#define TEST(name)                                                                  \
    static void PW_CAT(test_, name)();                                              \
    static pwtest::Register PW_CAT(reg_, name)(#name, PW_CAT(test_, name));         \
    static void PW_CAT(test_, name)()

#define CHECK(cond)                                                                 \
    do { pwtest::checks()++; if (!(cond)) pwtest::fail(__FILE__, __LINE__, #cond); } while (0)
#define CHECK_EQ(a, b)                                                              \
    do { pwtest::checks()++; const auto va_ = (a); const auto vb_ = (b);            \
         if (!(va_ == vb_)) pwtest::fail(__FILE__, __LINE__, std::string(#a " == " #b " (got ") + \
             std::to_string(va_) + " vs " + std::to_string(vb_) + ")"); } while (0)
#define CHECK_NEAR(a, b, eps)                                                       \
    do { pwtest::checks()++; const double va_ = (a); const double vb_ = (b);        \
         if (!(std::fabs(va_ - vb_) <= (eps))) pwtest::fail(__FILE__, __LINE__,     \
             std::string(#a " ~= " #b " (got ") + std::to_string(va_) + " vs " + std::to_string(vb_) + ")"); } while (0)
