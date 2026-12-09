#include <GeomAdaptor_Surface.hxx>
#include <Geom_CylindricalSurface.hxx>
#include <Geom_Plane.hxx>
#include <Geom_RectangularTrimmedSurface.hxx>
#include <Standard_TypeMismatch.hxx>
#include <gp.hxx>

#include <cmath>
#include <iostream>

namespace {
// Reproduce a disagreement between the OCCT descriptor and C++ RTTI
// without changing the process's actual type registry.
class MislabeledPlane final : public Geom_Plane {
public:
    using Geom_Plane::Geom_Plane;

    const occ::handle<Standard_Type> &DynamicType() const override {
        return STANDARD_TYPE(Geom_RectangularTrimmedSurface);
    }
};

class MislabeledCylinder final : public Geom_CylindricalSurface {
public:
    using Geom_CylindricalSurface::Geom_CylindricalSurface;

    const occ::handle<Standard_Type> &DynamicType() const override {
        return STANDARD_TYPE(Geom_RectangularTrimmedSurface);
    }
};

bool close(double a, double b) {
    return std::abs(a - b) < 1e-12;
}

bool evaluatesAsPlane(const GeomAdaptor_Surface &surface) {
    const auto point = surface.Value(3.0, -2.0);
    return surface.GetType() == GeomAbs_Plane
        && close(point.X(), 3.0) && close(point.Y(), -2.0) && close(point.Z(), 0.0);
}
}

int main() {
    const gp_Pln plane(gp::XOY());
    const occ::handle<Geom_Surface> plain = new Geom_Plane(plane);
    const occ::handle<Geom_Surface> trimmed = new Geom_RectangularTrimmedSurface(plain, 2.0, 4.0, -3.0, -1.0);
    const GeomAdaptor_Surface trim(trimmed);
    if (!evaluatesAsPlane(trim)
        || !close(trim.FirstUParameter(), 2.0) || !close(trim.LastUParameter(), 4.0)
        || !close(trim.FirstVParameter(), -3.0) || !close(trim.LastVParameter(), -1.0)) {
        std::cerr << "Trimmed plane lost its analytic support or UV bounds.\n";
        return 1;
    }

    const occ::handle<Geom_Surface> mislabeled = new MislabeledPlane(plane);
    if (!evaluatesAsPlane(GeomAdaptor_Surface(mislabeled))) {
        std::cerr << "Mislabeled plane lost its analytic geometry.\n";
        return 1;
    }

    const occ::handle<Geom_Surface> unsupported = new MislabeledCylinder(gp::XOY(), 2.0);
    try {
        const GeomAdaptor_Surface adapter(unsupported);
    } catch (const Standard_TypeMismatch &) {
        std::cout << "OCCT surface adaptor regression passed.\n";
        return 0;
    }
    std::cerr << "Unsupported descriptor mismatch did not report a type failure.\n";
    return 1;
}
