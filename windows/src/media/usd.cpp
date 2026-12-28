#include "usd.h"

#include <QHash>
#include <QStringList>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <functional>

namespace moga::usd {
namespace {

using l3d::Mat4;
using primitives::Mesh;

struct Bad {}; // a file that does not say what it should; caught in parse()

constexpr quint64 kMaxItems = 50'000'000; // of anything: more than this is a damaged count

// Little-endian reads with bounds.
struct Bytes {
    const uchar *data = nullptr;
    size_t size = 0;

    const uchar *at(quint64 offset, quint64 count) const
    {
        if (offset > size || count > size - offset)
            throw Bad{};
        return data + offset;
    }
    template <class T>
    T read(quint64 offset) const
    {
        T v;
        std::memcpy(&v, at(offset, sizeof(T)), sizeof(T)); // every machine this runs on is little-endian
        return v;
    }
};

// ---- Compression ------------------------------------------------------------------------------------

void lz4(const uchar *in, size_t inSize, std::vector<uchar> &out, size_t limit)
{
    size_t at = 0;
    const auto length = [&](size_t base) {
        if (base == 15) {
            uchar more;
            do {
                if (at >= inSize)
                    throw Bad{};
                more = in[at++];
                base += more;
            } while (more == 255);
        }
        return base;
    };
    while (at < inSize) {
        const uchar token = in[at++];
        const size_t literals = length(token >> 4);
        if (literals > inSize - at || out.size() + literals > limit)
            throw Bad{};
        out.insert(out.end(), in + at, in + at + literals);
        at += literals;
        if (at == inSize)
            return; // the last sequence has no match
        if (inSize - at < 2)
            throw Bad{};
        const size_t distance = size_t(in[at]) | size_t(in[at + 1]) << 8;
        at += 2;
        const size_t match = length(token & 15) + 4;
        if (distance == 0 || distance > out.size() || out.size() + match > limit)
            throw Bad{};
        for (size_t i = 0, from = out.size() - distance; i < match; ++i)
            out.push_back(out[from + i]);
    }
}

// TfFastCompression: a chunk count, then one block, or each block after its size.
std::vector<uchar> inflate(const Bytes &file, quint64 offset, quint64 compressed, quint64 expected)
{
    if (expected > kMaxItems * 16 || compressed < 1)
        throw Bad{};
    const uchar *in = file.at(offset, compressed);
    std::vector<uchar> out;
    out.reserve(size_t(std::min<quint64>(expected, compressed * 255)));
    const int chunks = in[0];
    if (chunks == 0) {
        lz4(in + 1, size_t(compressed - 1), out, size_t(expected));
    } else {
        quint64 at = offset + 1;
        for (int i = 0; i < chunks; ++i) {
            const qint32 size = file.read<qint32>(at);
            at += 4;
            if (size < 0 || at + quint64(size) > offset + compressed)
                throw Bad{};
            lz4(file.at(at, quint64(size)), size_t(size), out, size_t(expected));
            at += quint64(size);
        }
    }
    return out;
}

// Integers are stored as differences: the commonest one, two bits for each, then those that do not fit.
template <class Int> // qint32 or qint64
std::vector<Int> integers(const Bytes &file, quint64 offset, quint64 compressed, quint64 count)
{
    if (count > kMaxItems)
        throw Bad{};
    std::vector<Int> out;
    if (count == 0)
        return out;
    const quint64 codes = (count * 2 + 7) / 8;
    const std::vector<uchar> raw = inflate(file, offset, compressed, sizeof(Int) + codes + count * sizeof(Int));
    const Bytes in{raw.data(), raw.size()};
    const Int common = in.read<Int>(0);
    in.at(sizeof(Int), codes);
    quint64 at = sizeof(Int) + codes;
    std::make_unsigned_t<Int> value = 0; // wraps like the writer's
    out.reserve(size_t(count));
    const auto take = [&](auto sample) {
        const auto v = in.read<decltype(sample)>(at);
        at += sizeof(v);
        return Int(v);
    };
    for (quint64 i = 0; i < count; ++i) {
        Int step = common;
        switch (raw[size_t(sizeof(Int) + i / 4)] >> (i % 4 * 2) & 3) {
        case 1: step = sizeof(Int) == 4 ? take(qint8()) : take(qint16()); break;
        case 2: step = sizeof(Int) == 4 ? take(qint16()) : take(qint32()); break;
        case 3: step = take(Int()); break;
        default: break;
        }
        value += std::make_unsigned_t<Int>(step);
        out.push_back(Int(value));
    }
    return out;
}

double half(quint16 h)
{
    const int exponent = h >> 10 & 31, mantissa = h & 1023;
    const double v = exponent == 0 ? std::ldexp(mantissa, -24) : exponent == 31 ? 0 : std::ldexp(1024 + mantissa, exponent - 25);
    return h & 0x8000 ? -v : v;
}

// ---- The crate --------------------------------------------------------------------------------------

enum Type { Int = 3, UInt = 4, Int64 = 5, UInt64 = 6, Half = 7, Float = 8, Double = 9, Token = 11, Matrix4d = 15,
            Quatd = 16, Quatf = 17, Quath = 18, Vec2d = 19, Vec3d = 23, Vec3f = 24, Vec3h = 25,
            PathListOp = 34, TokenVector = 41, Specifier = 42, TimeSamples = 46 };

struct Prim {
    QString name, typeName;
    int specifier = 0; // 0 def, 1 over, 2 class
    std::vector<int> children;
    QHash<QString, quint64> attributes; // name -> value
    QHash<QString, quint64> targets;    // relationship -> path list
};

class Crate {
public:
    explicit Crate(Bytes file) : m_file(file)
    {
        if (std::memcmp(file.at(0, 8), "PXR-USDC", 8) != 0)
            throw Bad{};
        m_version = file.at(8, 2)[0] * 256 + file.at(8, 2)[1];
        if (m_version < 4) // 0.4 (2017) brought the layout read here
            throw Bad{};
        const quint64 toc = quint64(file.read<qint64>(16)), sections = file.read<quint64>(toc);
        if (sections > 64)
            throw Bad{};
        for (quint64 i = 0; i < sections; ++i) {
            const quint64 entry = toc + 8 + i * 32;
            const char *name = reinterpret_cast<const char *>(file.at(entry, 16));
            m_sections.insert(QByteArray(name, int(qstrnlen(name, 16))), quint64(file.read<qint64>(entry + 16)));
        }
        readTokens();
        readFields();
        readPaths();
        readSpecs();
    }

    std::vector<Prim> prims; // 0 is the root of the layer
    QString upAxis;

    int primAt(quint32 path) const { return path < m_primOfPath.size() ? m_primOfPath[path] : -1; }

    // A number, vector, quaternion (x, y, z, w), matrix or array of them, flat. An animated one gives its first sample.
    std::vector<double> numbers(quint64 rep, int depth = 0) const
    {
        const int type = int(rep >> 48 & 255);
        const quint64 payload = rep & 0xFFFFFFFFFFFFull;
        const bool array = rep >> 63 & 1, inlined = rep >> 62 & 1, compressed = rep >> 61 & 1;
        std::vector<double> out;
        if (type == TimeSamples) {
            const quint64 sample = depth == 0 ? firstSample(payload) : 0;
            return sample ? numbers(sample, 1) : out;
        }
        int width = 1, unit = type; // components, and the type of each
        switch (type) {
        case Int: case UInt: case Int64: case UInt64: case Half: case Float: case Double: break;
        case Matrix4d: width = 16; unit = Double; break;
        case Quatd: width = 4; unit = Double; break;
        case Quatf: width = 4; unit = Float; break;
        case Quath: width = 4; unit = Half; break;
        case Vec3d: width = 3; unit = Double; break;
        case Vec3f: width = 3; unit = Float; break;
        case Vec3h: width = 3; unit = Half; break;
        default: return out;
        }
        if (array) {
            if (payload == 0)
                return out; // empty
            quint64 at = payload, count;
            if (m_version < 5)
                at += 4; // an unused rank
            if (m_version < 7) {
                count = m_file.read<quint32>(at);
                at += 4;
            } else {
                count = m_file.read<quint64>(at);
                at += 8;
            }
            if (count > kMaxItems)
                throw Bad{};
            if (compressed && count >= 16 && (type == Int || type == UInt)) {
                const auto v = integers<qint32>(m_file, at + 8, m_file.read<quint64>(at), count);
                return {v.begin(), v.end()};
            }
            if (compressed && count >= 16) // compressed reals: only made for lone floats, which no mesh needs
                return out;
            return plain(at, count * quint64(width), unit);
        }
        if (!inlined)
            return plain(payload, quint64(width), unit);
        const auto small = [payload](int i) { return double(qint8(payload >> (8 * i) & 255)); };
        if (type == Matrix4d) { // only its diagonal, in bytes
            out.assign(16, 0.0);
            for (int i = 0; i < 4; ++i)
                out[size_t(i * 5)] = small(i);
        } else if (width > 1) {
            for (int i = 0; i < width; ++i)
                out.push_back(small(i));
        } else if (type == Float || type == Double) {
            const quint32 bits = quint32(payload);
            float f;
            std::memcpy(&f, &bits, 4);
            out.push_back(double(f));
        } else if (type == Half) {
            out.push_back(half(quint16(payload)));
        } else {
            out.push_back(double(qint32(quint32(payload))));
        }
        return out;
    }

    QStringList tokens(quint64 rep) const
    {
        const int type = int(rep >> 48 & 255);
        const quint64 payload = rep & 0xFFFFFFFFFFFFull;
        const bool array = rep >> 63 & 1, inlined = rep >> 62 & 1;
        if (type == Token && !array)
            return {token(inlined ? quint32(payload) : m_file.read<quint32>(payload))};
        QStringList out;
        if ((type != Token && type != TokenVector) || payload == 0)
            return out;
        quint64 at = payload, count;
        if (type == Token && m_version < 5)
            at += 4;
        if (type == Token && m_version < 7) {
            count = m_file.read<quint32>(at);
            at += 4;
        } else {
            count = m_file.read<quint64>(at);
            at += 8;
        }
        if (count > 100'000)
            throw Bad{};
        for (quint64 i = 0; i < count; ++i)
            out << token(m_file.read<quint32>(at + i * 4));
        return out;
    }

    // The first path of a relationship's list.
    int target(quint64 rep) const
    {
        if (int(rep >> 48 & 255) != PathListOp || (rep >> 62 & 1))
            return -1;
        quint64 at = rep & 0xFFFFFFFFFFFFull;
        const uchar header = m_file.read<uchar>(at++);
        for (const int bit : {2, 4, 32, 64, 8, 16}) { // explicit, added, prepended, appended, deleted, ordered
            if (!(header & bit))
                continue;
            const quint64 count = m_file.read<quint64>(at);
            if (count > 0 && bit != 8 && bit != 16)
                return primAt(m_file.read<quint32>(at + 8));
            if (count > kMaxItems)
                throw Bad{};
            at += 8 + count * 4;
        }
        return -1;
    }

private:
    quint64 section(const char *name) const
    {
        const auto it = m_sections.constFind(QByteArray(name));
        if (it == m_sections.constEnd())
            throw Bad{};
        return *it;
    }
    QString token(quint32 i) const { return i < quint32(m_tokens.size()) ? m_tokens.at(int(i)) : QString(); }

    std::vector<double> plain(quint64 at, quint64 count, int unit) const
    {
        const quint64 size = unit == Double || unit == Int64 || unit == UInt64 ? 8 : unit == Half ? 2 : 4;
        m_file.at(at, count * size);
        std::vector<double> out;
        out.reserve(size_t(count));
        for (quint64 i = 0; i < count; ++i, at += size)
            switch (unit) {
            case Double: out.push_back(m_file.read<double>(at)); break;
            case Float: out.push_back(double(m_file.read<float>(at))); break;
            case Half: out.push_back(half(m_file.read<quint16>(at))); break;
            case UInt: out.push_back(double(m_file.read<quint32>(at))); break;
            case Int: out.push_back(double(m_file.read<qint32>(at))); break;
            default: out.push_back(double(m_file.read<qint64>(at))); break;
            }
        return out;
    }

    // Time samples: the way to the times, those, then the way to as many values.
    quint64 firstSample(quint64 payload) const
    {
        const quint64 times = payload + quint64(m_file.read<qint64>(payload)); // times' value sits there
        const quint64 after = times + 8;
        const quint64 values = after + quint64(m_file.read<qint64>(after));
        if (m_file.read<quint64>(values) == 0)
            return 0;
        return m_file.read<quint64>(values + 8);
    }

    void readTokens()
    {
        const quint64 at = section("TOKENS");
        const quint64 count = m_file.read<quint64>(at), size = m_file.read<quint64>(at + 8), packed = m_file.read<quint64>(at + 16);
        if (count > kMaxItems)
            throw Bad{};
        const std::vector<uchar> text = inflate(m_file, at + 24, packed, size);
        size_t from = 0;
        for (size_t i = 0; i < text.size() && quint64(m_tokens.size()) < count; ++i)
            if (text[i] == 0) {
                m_tokens << QString::fromUtf8(reinterpret_cast<const char *>(text.data()) + from, qsizetype(i - from));
                from = i + 1;
            }
    }

    // One run of compressed integers after its size; `at` moves past it.
    std::vector<qint32> run(quint64 &at, quint64 count) const
    {
        const quint64 packed = m_file.read<quint64>(at);
        auto out = integers<qint32>(m_file, at + 8, packed, count);
        at += 8 + packed;
        return out;
    }

    void readFields()
    {
        quint64 at = section("FIELDS");
        const quint64 count = m_file.read<quint64>(at);
        at += 8;
        m_fieldNames = run(at, count);
        const quint64 packed = m_file.read<quint64>(at);
        const std::vector<uchar> raw = inflate(m_file, at + 8, packed, count * 8);
        if (raw.size() != count * 8)
            throw Bad{};
        m_fieldValues.resize(size_t(count));
        std::memcpy(m_fieldValues.data(), raw.data(), raw.size());

        at = section("FIELDSETS");
        const quint64 sets = m_file.read<quint64>(at);
        at += 8;
        m_fieldSets = run(at, sets);
    }

    void readPaths()
    {
        quint64 at = section("PATHS");
        const quint64 total = m_file.read<quint64>(at), count = m_file.read<quint64>(at + 8);
        if (total > kMaxItems || count > kMaxItems)
            throw Bad{};
        at += 16;
        const auto index = run(at, count), element = run(at, count), jump = run(at, count);
        m_paths.resize(size_t(total));
        // A node, then its children, then its brothers `jump` places on. An explicit stack: files nest deep.
        std::vector<std::pair<size_t, int>> pending{{0, -1}};
        size_t visited = 0;
        while (!pending.empty()) {
            auto [i, parent] = pending.back();
            pending.pop_back();
            while (true) {
                if (i >= count || ++visited > count || index[i] < 0 || quint64(index[i]) >= total)
                    throw Bad{};
                Path &p = m_paths[size_t(index[i])];
                p.parent = parent;
                if (parent >= 0) {
                    p.property = element[i] < 0;
                    p.name = token(quint32(std::abs(element[i])));
                }
                const int j = jump[i];
                if (j > 0) { // both: the brother waits
                    pending.push_back({i + size_t(j), parent});
                    parent = index[i];
                } else if (j == -1) {
                    parent = index[i];
                } else if (j != 0) {
                    break; // a leaf
                }
                ++i;
            }
        }
    }

    void readSpecs()
    {
        quint64 at = section("SPECS");
        const quint64 count = m_file.read<quint64>(at);
        at += 8;
        const auto paths = run(at, count), sets = run(at, count), types = run(at, count);
        m_primOfPath.assign(m_paths.size(), -1);
        prims.emplace_back();
        const auto fields = [&](qint32 set, const std::function<void(const QString &, quint64)> &visit) {
            for (size_t i = size_t(std::max(0, set)); i < m_fieldSets.size() && m_fieldSets[i] >= 0; ++i)
                if (const size_t f = size_t(m_fieldSets[i]); f < m_fieldNames.size() && f < m_fieldValues.size())
                    visit(token(quint32(m_fieldNames[f])), m_fieldValues[f]);
        };
        constexpr int kAttribute = 1, kPrim = 6, kPseudoRoot = 7, kRelationship = 8;
        for (size_t i = 0; i < count; ++i) {
            if (paths[i] < 0 || size_t(paths[i]) >= m_paths.size())
                throw Bad{};
            if (types[i] == kPseudoRoot) {
                m_primOfPath[size_t(paths[i])] = 0;
                fields(sets[i], [&](const QString &name, quint64 value) {
                    if (name == QLatin1String("upAxis"))
                        upAxis = tokens(value).value(0);
                });
            } else if (types[i] == kPrim) {
                Prim p;
                p.name = m_paths[size_t(paths[i])].name;
                fields(sets[i], [&](const QString &name, quint64 value) {
                    if (name == QLatin1String("typeName"))
                        p.typeName = tokens(value).value(0);
                    else if (name == QLatin1String("specifier") && int(value >> 48 & 255) == Specifier)
                        p.specifier = int(value & 255);
                });
                m_primOfPath[size_t(paths[i])] = int(prims.size());
                prims.push_back(std::move(p));
            }
        }
        for (size_t i = 0; i < count; ++i) {
            const Path &path = m_paths[size_t(paths[i])];
            const int owner = path.parent >= 0 ? m_primOfPath[size_t(path.parent)] : -1;
            if (owner < 0)
                continue;
            if (types[i] == kPrim) {
                prims[size_t(owner)].children.push_back(m_primOfPath[size_t(paths[i])]);
            } else if (types[i] == kAttribute) {
                quint64 fixed = 0, moving = 0;
                fields(sets[i], [&](const QString &name, quint64 value) {
                    if (name == QLatin1String("default"))
                        fixed = value;
                    else if (name == QLatin1String("timeSamples"))
                        moving = value;
                });
                if (fixed || moving)
                    prims[size_t(owner)].attributes.insert(path.name, moving ? moving : fixed);
            } else if (types[i] == kRelationship) {
                fields(sets[i], [&](const QString &name, quint64 value) {
                    if (name == QLatin1String("targetPaths"))
                        prims[size_t(owner)].targets.insert(path.name, value);
                });
            }
        }
    }

    struct Path {
        int parent = -1;
        bool property = false;
        QString name;
    };
    Bytes m_file;
    int m_version = 0;
    QHash<QByteArray, quint64> m_sections;
    QStringList m_tokens;
    std::vector<qint32> m_fieldNames, m_fieldSets;
    std::vector<quint64> m_fieldValues;
    std::vector<Path> m_paths;
    std::vector<int> m_primOfPath;
};

// ---- The scene --------------------------------------------------------------------------------------

Mat4 quaternion(double x, double y, double z, double w)
{
    const double n = std::sqrt(x * x + y * y + z * z + w * w);
    if (n < 1e-9)
        return {};
    x /= n; y /= n; z /= n; w /= n;
    Mat4 r;
    r.at(0, 0) = 1 - 2 * (y * y + z * z); r.at(1, 0) = 2 * (x * y - z * w);     r.at(2, 0) = 2 * (x * z + y * w);
    r.at(0, 1) = 2 * (x * y + z * w);     r.at(1, 1) = 1 - 2 * (x * x + z * z); r.at(2, 1) = 2 * (y * z - x * w);
    r.at(0, 2) = 2 * (x * z - y * w);     r.at(1, 2) = 2 * (y * z + x * w);     r.at(2, 2) = 1 - 2 * (x * x + y * y);
    return r;
}

Mat4 step(const QString &op, const std::vector<double> &v, bool inverse)
{
    const auto turn = [inverse](QChar axis, double degrees) {
        const double a = degrees * l3d::kDeg * (inverse ? -1 : 1);
        return axis == QLatin1Char('X') ? l3d::rotX(a) : axis == QLatin1Char('Y') ? l3d::rotY(a) : l3d::rotZ(a);
    };
    const double sign = inverse ? -1 : 1;
    if (op == QLatin1String("translate") && v.size() == 3)
        return l3d::translation(sign * v[0], sign * v[1], sign * v[2]);
    if (op == QLatin1String("scale") && v.size() == 3) {
        const auto k = [inverse](double s) { return inverse && std::abs(s) > 1e-12 ? 1 / s : s; };
        return l3d::scaling(k(v[0]), k(v[1]), k(v[2]));
    }
    if (op == QLatin1String("orient") && v.size() == 4)
        return quaternion(sign * v[0], sign * v[1], sign * v[2], v[3]);
    if (op == QLatin1String("transform") && v.size() == 16 && !inverse) { // rows of a row vector: Mat4's own order
        Mat4 m;
        std::copy(v.begin(), v.end(), m.m.begin());
        return m;
    }
    if (op.startsWith(QLatin1String("rotate"))) {
        const QString axes = op.mid(6); // the order they are applied in
        if (axes.size() == 1 && v.size() == 1)
            return turn(axes.at(0), v[0]);
        if (axes.size() == 3 && v.size() == 3) {
            Mat4 m;
            for (const QChar axis : axes) {
                const Mat4 own = turn(axis, v[size_t(std::clamp(axis.unicode() - 'X', 0, 2))]);
                m = inverse ? m * own : own * m;
            }
            return m;
        }
    }
    return {};
}

struct Scene {
    const Crate &crate;
    Mesh out;
    QHash<int, int> paints; // material -> its colour in `out`

    std::vector<double> value(const Prim &p, const char *name) const
    {
        const auto it = p.attributes.constFind(QLatin1String(name));
        return it == p.attributes.constEnd() ? std::vector<double>{} : crate.numbers(*it);
    }
    QString word(const Prim &p, const char *name) const
    {
        const auto it = p.attributes.constFind(QLatin1String(name));
        return it == p.attributes.constEnd() ? QString() : crate.tokens(*it).value(0);
    }

    int addPaint(const std::vector<double> &c)
    {
        const auto unit = [](double v) { // USD colours are linear
            v = std::clamp(v, 0.0, 1.0);
            return float(v <= 0.0031308 ? v * 12.92 : 1.055 * std::pow(v, 1 / 2.4) - 0.055);
        };
        out.paints.push_back(QColor::fromRgbF(unit(c[0]), unit(c[1]), unit(c[2])));
        return int(out.paints.size()) - 1;
    }
    std::vector<double> diffuse(int prim, int depth = 0) const
    {
        const Prim &p = crate.prims[size_t(prim)];
        if (auto c = value(p, "inputs:diffuseColor"); c.size() == 3)
            return c;
        if (depth < 8)
            for (const int child : p.children)
                if (auto c = diffuse(child, depth + 1); !c.empty())
                    return c;
        return {};
    }
    // The colour of the material bound to a prim, or `inherited`.
    int paintOf(const Prim &p, int inherited)
    {
        const auto it = p.targets.constFind(QStringLiteral("material:binding"));
        const int material = it == p.targets.constEnd() ? -1 : crate.target(*it);
        if (material < 0)
            return inherited;
        if (!paints.contains(material)) {
            const auto c = diffuse(material);
            paints.insert(material, c.empty() ? -1 : addPaint(c));
        }
        return paints.value(material);
    }

    void addMesh(const Prim &p, const Mat4 &world, int paint)
    {
        const std::vector<double> points = value(p, "points"), counts = value(p, "faceVertexCounts"),
                                  corners = value(p, "faceVertexIndices");
        const size_t n = points.size() / 3;
        if (n == 0 || corners.empty())
            return;
        if (paint < 0)
            if (const auto c = value(p, "primvars:displayColor"); c.size() >= 3)
                paint = addPaint(c);
        std::vector<int> faces(counts.size(), paint);
        for (const int child : p.children) { // parts of the mesh with a material of their own
            const Prim &subset = crate.prims[size_t(child)];
            if (subset.typeName != QLatin1String("GeomSubset"))
                continue;
            const int own = paintOf(subset, paint);
            for (const double f : value(subset, "indices"))
                if (f >= 0 && f < double(faces.size()))
                    faces[size_t(f)] = own;
        }
        const int base = int(out.vertices.size());
        for (size_t i = 0; i < n; ++i)
            out.vertices.push_back(l3d::point(world, {points[i * 3], points[i * 3 + 1], points[i * 3 + 2]}));
        const auto corner = [&](size_t i) { return corners[i] >= 0 && corners[i] < double(n) ? int(corners[i]) : -1; };
        size_t at = 0;
        for (size_t f = 0; f < counts.size(); ++f) {
            const size_t sides = counts[f] > 0 ? size_t(counts[f]) : 0;
            if (sides > corners.size() - at)
                break;
            for (size_t i = 1; i + 1 < sides; ++i) {
                const int a = corner(at), b = corner(at + i), c = corner(at + i + 1);
                if (a >= 0 && b >= 0 && c >= 0)
                    out.triangles.push_back({base + a, base + b, base + c, faces[f]});
            }
            at += sides;
        }
    }

    void visit(int index, const Mat4 &above, int paint, int depth)
    {
        const Prim &p = crate.prims[size_t(index)];
        if (depth > 256 || out.vertices.size() > kMaxItems || p.specifier != 0)
            return;
        const QString purpose = word(p, "purpose");
        if (word(p, "visibility") == QLatin1String("invisible") || purpose == QLatin1String("guide")
            || purpose == QLatin1String("proxy"))
            return;
        Mat4 world = above;
        if (const auto order = p.attributes.constFind(QStringLiteral("xformOpOrder")); order != p.attributes.constEnd())
            for (QString op : crate.tokens(*order)) {
                if (op == QLatin1String("!resetXformStack!")) {
                    world = {};
                    continue;
                }
                const bool inverse = op.startsWith(QLatin1String("!invert!"));
                if (inverse)
                    op.remove(0, 8);
                if (const auto it = p.attributes.constFind(op); it != p.attributes.constEnd())
                    world = world * step(op.section(QLatin1Char(':'), 1, 1), crate.numbers(*it), inverse);
            }
        paint = paintOf(p, paint);
        if (p.typeName == QLatin1String("Mesh"))
            addMesh(p, world, paint);
        for (const int child : p.children)
            visit(child, world, paint, depth + 1);
    }
};

// The first file of the package, which is its root layer. USDZ never compresses its entries.
Bytes rootLayer(const Bytes &file)
{
    if (file.size < 30 || file.read<quint32>(0) != 0x04034B50)
        return file;
    if (file.read<quint16>(8) != 0)
        throw Bad{};
    const quint64 start = 30 + quint64(file.read<quint16>(26)) + file.read<quint16>(28);
    const quint64 size = file.read<quint32>(18); // 0 when it is only written after the data
    file.at(start, size);
    return {file.data + start, size_t(size ? size : file.size - start)};
}

} // namespace

std::optional<Mesh> parse(const QByteArray &data)
{
    try {
        const Crate crate(rootLayer({reinterpret_cast<const uchar *>(data.constData()), size_t(data.size())}));
        Scene scene{crate, {}, {}};
        scene.out.color = QColor::fromRgbF(0.78f, 0.80f, 0.84f); // the Mac's colour without a material
        scene.visit(0, {}, -1, 0);
        if (scene.out.triangles.empty())
            return std::nullopt;
        for (l3d::Vec3 &v : scene.out.vertices) // Y is up unless the file says Z; then the port's Y down
            v = crate.upAxis == QLatin1String("Z") ? l3d::Vec3{v.x, -v.z, v.y} : l3d::Vec3{v.x, -v.y, -v.z};
        return scene.out;
    } catch (const Bad &) {
        return std::nullopt;
    }
}

} // namespace moga::usd
