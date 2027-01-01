// Lets slic3r/Utils/ColorSpaceConvert.cpp compile without wxWidgets. The engine needs its colour maths
// to calculate flushing volumes; only two helpers at the end of that file use wxColour.
#pragma once

class wxColour
{
public:
    wxColour() = default;
    wxColour(int red, int green, int blue, int alpha = 255)
        : m_red(red), m_green(green), m_blue(blue), m_alpha(alpha)
    {}

    int Red() const { return m_red; }
    int Green() const { return m_green; }
    int Blue() const { return m_blue; }
    int Alpha() const { return m_alpha; }

private:
    int m_red   = 0;
    int m_green = 0;
    int m_blue  = 0;
    int m_alpha = 255;
};
