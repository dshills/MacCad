#include <GeomAdaptor_Surface.hxx>
#include <GeomGridEval_BSplineSurface.hxx>
#include <Geom_BSplineSurface.hxx>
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

// MOD-33. Exercise a wide, rational spline row, then cross a knot.
// The grid evaluator must agree with independent pointwise evaluation.
bool splineGridMatchesSurface() {
    NCollection_Array2<gp_Pnt> poles(1, 10, 1, 8);
    NCollection_Array2<double> weights(1, 10, 1, 8);
    for (int i = 1; i <= 10; ++i) {
        for (int j = 1; j <= 8; ++j) {
            poles(i, j) = gp_Pnt(i, j, std::sin(i * 0.6) * std::cos(j * 0.7));
            weights(i, j) = 1.0 + ((i + j) % 3) * 0.125;
        }
    }
    NCollection_Array1<double> u(1, 3), v(1, 2), samples(1, 17);
    NCollection_Array1<int> um(1, 3), vm(1, 2);
    u(1) = v(1) = 0; u(2) = 0.5; u(3) = v(2) = 1;
    um(1) = um(3) = 9; um(2) = 1; vm(1) = vm(2) = 8;
    const occ::handle<Geom_BSplineSurface> skin = new Geom_BSplineSurface(poles, weights, u, v, um, vm, 8, 7);
    for (int i = 1; i <= 17; ++i) { samples(i) = (i - 1) / 16.0; }
    for (int pass = 0; pass < 2; ++pass) {
        if (pass) { skin->ExchangeUV(); }
        const GeomGridEval_BSplineSurface evaluator(skin);
        const auto points = evaluator.EvaluateGrid(samples, samples);
        const auto first = evaluator.EvaluateGridD1(samples, samples);
        const auto second = evaluator.EvaluateGridD2(samples, samples);
        for (int i = 1; i <= 17; ++i) {
            for (int j = 1; j <= 17; ++j) {
                const auto ref = skin->EvalD2(samples(i), samples(j));
                const auto &a = first(i, j);
                const auto &b = second(i, j);
                if (!(points(i, j).Distance(ref.Point) < 1e-10 && a.Point.Distance(ref.Point) < 1e-10 &&
                      b.Point.Distance(ref.Point) < 1e-10 && (a.D1U - ref.D1U).Magnitude() < 1e-9 &&
                      (a.D1V - ref.D1V).Magnitude() < 1e-9 && (b.D2U - ref.D2U).Magnitude() < 1e-8 &&
                      (b.D2UV - ref.D2UV).Magnitude() < 1e-8 && (b.D2V - ref.D2V).Magnitude() < 1e-8)) {
                    return false;
                }
            }
        }
    }
    return true;
}
}

int main() {
    if (!splineGridMatchesSurface()) {
        std::cerr << "Spline grid changed position or derivatives within a span or across a knot.\n";
        return 1;
    }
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
