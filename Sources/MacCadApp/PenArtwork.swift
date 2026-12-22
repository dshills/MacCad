import Foundation
import simd

/// MOD-74. Strokes use Cartesian coordinates. SVG paths enter in page coordinates.
enum PenArtwork {
    typealias P = SIMD2<Double>
    typealias Lines = [[P]]
    static func butterfly() -> Lines {
        var lines = Lines()
        for side in [-1.0,1] {
            let shape = "M 0 0 C 14 -25 36 -26 19 -1 Q 17 1 12 1 C 29 10 12 28 0 3 L 0 0 M 0 2 Q 12 -16 18 -12 Q 22 -6 0 2 M 0 4 Q 17 2 12 11 Q 9 16 0 4"
            let curves = (try? svg(shape)) ?? []
            lines += curves.map { $0.map { P(side * $0.x,$0.y) } }
            lines.append([P(0,-10),P(0,9),P(2*side,14),P(6*side,17)])
        }
        return lines
    }
    // One-line lettering. Digits are XY pairs on a 4 × 6 drafting grid.
    static let alphabet: [Character:String] = [
        "A":"002640 1333","B":"00063645443303 3342413000","C":"4536160501103041",
        "D":"00062645412000","E":"46060040 0333","F":"000646 0333","G":"4516050100404323",
        "H":"0006 0343 4640","I":"0646 2620 0040","J":"0646413001","K":"0006 460340",
        "L":"060040","M":"0006234640","N":"00064046","O":"100105163645413010",
        "P":"00063645433303","Q":"100105163645413010 2240","R":"00063645433303 2340",
        "S":"453616050413334241301001","T":"0646 2620","U":"060110304146","V":"062046",
        "W":"0610233046","X":"0640 0046","Y":"062346 2320","Z":"06460040",
        "0":"100105163645413010 0046","1":"052620 1030","2":"05163645440040",
        "3":"063645342343413000","4":"40460343","5":"4606033342413000","6":"360601103041423303",
        "7":"064610","8":"130516364533134130100113","9":"10414536160503123243",
        "-":"0343","!":"2622 2120","'":"2625",".":"2120"
    ]
    static func lettering(_ text:String) throws -> Lines {
        let word = text.uppercased()
        guard (1...18).contains(word.count) else { throw MCPFailure("Enter 1–18 letters or digits.") }
        var out = Lines()
        for (i,c) in word.enumerated() where c != " " {
            guard let code = alphabet[c] else { throw MCPFailure("Use A–Z, digits, spaces, periods, apostrophes, hyphens or !") }
            for stroke in code.split(separator:" ") {
                let v = stroke.compactMap(\.wholeNumberValue)
                out.append(stride(from:0,to:v.count-1,by:2).map { P(Double(6*i+v[$0]), Double(v[$0+1])) })
            }
        }
        return out
    }

    /// Parse a bounded, literal path subset. Never resolve XML entities or links.
    static func svg(_ xml:String) throws -> Lines {
        guard xml.utf8.count <= 60000, !xml.contains("<!"), !xml.contains("transform="),
              !xml.contains("transform "), !xml.contains("<use") else {
            throw MCPFailure("Flatten transforms and references, then paste plain SVG paths up to 60 KB.")
        }
        let paths = try NSRegularExpression(pattern:#"<path\b[^>]*?\sd\s*=\s*["']([^"']+)["']"#)
        let ns = xml as NSString
        let values = paths.matches(in:xml,range:NSRange(location:0,length:ns.length)).map { ns.substring(with:$0.range(at:1)) }
        let data = xml.contains("<") ? values : [xml]
        let tokens = try NSRegularExpression(pattern:#"[A-Za-z]|[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[Ee][+-]?\d+)?|[^\s,]"#)
        let invalid = MCPFailure("Provide SVG path data using M, L, H, V, C, Q and Z. Convert other elements to paths.")
        guard !data.isEmpty else { throw invalid }
        var all = Lines()
        for s in data {
            let raw = s as NSString
            let a = tokens.matches(in:s,range:NSRange(location:0,length:raw.length)).map { raw.substring(with:$0.range) }
            var i=0, command="", pen=P.zero, line=[P]()
            func number() throws -> Double {
                guard i<a.count, let x=Double(a[i]), abs(x)<=1e6 else { throw invalid }
                i += 1
                return x
            }
            func finish() {
                if line.count>1 { all.append(line.map { P($0.x,-$0.y) }) }
                line=[]
            }
            while i<a.count {
                if a[i].first?.isLetter == true { command=a[i]; i += 1 }
                let origin = command == command.lowercased() ? pen : .zero
                func read() throws -> P { try P(number(),number()) + origin }
                if command.uppercased() != "M" && line.isEmpty { throw invalid }
                switch command.uppercased() {
                case "M": finish(); pen=try read(); command = command == "M" ? "L":"l"
                case "L": pen=try read()
                case "H": pen.x=try number()+origin.x
                case "V": pen.y=try number()+origin.y
                case "Q","C":
                    let control=try read(), next=try read()
                    let cubic = command.uppercased()=="C"
                    let end = cubic ? try read():next
                    for j in 1..<16 {
                        let t=Double(j)/16, u=1-t
                        let p=pen*u+control*t, q=control*u+next*t
                        let mid=p*u+q*t
                        let last=q*u+(next*u+end*t)*t
                        line.append(cubic ? mid*u+last*t : mid)
                    }
                    pen=end
                case "Z":
                    guard let start=line.first else { throw invalid }
                    pen=start; line.append(pen); finish(); command=""
                    continue
                default: throw invalid
                }
                line.append(pen)
                guard line.count<=8192,all.count<=64 else { throw invalid }
            }
            finish()
        }
        return all
    }
}
