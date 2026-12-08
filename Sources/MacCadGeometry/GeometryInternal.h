#pragma once

#include "MacCadGeometry.h"

#include <NCollection_IndexedMap.hxx>
#include <Standard_Failure.hxx>
#include <TopTools_ShapeMapHasher.hxx>
#include <TopoDS_Shape.hxx>

#include <memory>
#include <string>
#include <vector>

class gp_Pnt;

struct ShapeTag {
    TopoDS_Shape shape;
    std::string key;
    uint32_t ordinal = 0;
};

struct MCGShape {
    TopoDS_Shape solid;
    std::vector<ShapeTag> tags;
    std::string bodyKey;
};

struct MCGSolids { std::vector<std::unique_ptr<MCGShape>> shapes; };

namespace maccad {
using ShapeMap = NCollection_IndexedMap<TopoDS_Shape, TopTools_ShapeMapHasher>;
MCGStatus status(MCGCode code = MCG_OK, const char *message = "");
MCGStatus properties(const TopoDS_Shape &shape, MCGProperties &result);
MCGPoint point(const gp_Pnt &value);
void tagImportedShape(MCGShape &shape, const uint8_t *data, size_t count);

template <typename Action>
MCGStatus guarded(Action action) noexcept {
    try {
        return action();
    } catch (const Standard_Failure &error) {
        return status(MCG_KERNEL_ERROR, error.what());
    } catch (const std::exception &error) {
        return status(MCG_KERNEL_ERROR, error.what());
    } catch (...) {
        return status(MCG_KERNEL_ERROR, "Unknown geometry failure");
    }
}
}
