import Foundation

/// Small, tasteful starting points for a new diagram (the editor's starter chips), and one of each
/// kind Type draws (used by the tests).
enum DiagramSamples {
    struct Starter: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let code: String
    }

    static let starters: [Starter] = [
        Starter(id: "flowchart", title: "Flowchart", symbol: "arrow.triangle.branch", code: flowchart),
        Starter(id: "sequence", title: "Sequence", symbol: "arrow.left.arrow.right", code: sequence),
        Starter(id: "mindmap", title: "Mind map", symbol: "point.3.connected.trianglepath.dotted", code: mindmap),
        Starter(id: "timeline", title: "Timeline", symbol: "calendar.day.timeline.left", code: timeline),
    ]

    static let flowchart = """
    flowchart LR
        idea([An idea]) --> draft[Write a draft]
        draft --> review{Reads well?}
        review -- Yes --> publish([Publish])
        review -- Not yet --> draft
    """

    static let sequence = """
    sequenceDiagram
        participant Writer
        participant Editor
        Writer->>Editor: Sends the draft
        Editor-->>Writer: Notes and questions
        Writer->>Editor: Revised draft
        Note over Writer,Editor: Repeat until it sings
    """

    static let mindmap = """
    mindmap
      root((Essay))
        Argument
          Claim
          Evidence
        Voice
          Tone
          Rhythm
        Shape
          Opening
          Ending
    """

    static let timeline = """
    timeline
        title A writing year
        Spring : First notes : Outline
        Summer : Drafting
        Autumn : Revision : Feedback
        Winter : Published
    """

    static let classDiagram = """
    classDiagram
        class Notebook {
          +String name
          +pages() Page[]
        }
        class Page {
          +String title
          +Date modified
          +wordCount() Int
        }
        Notebook "1" --> "*" Page : holds
    """

    static let stateDiagram = """
    stateDiagram-v2
        [*] --> Draft
        Draft --> Review : submit
        Review --> Draft : changes
        Review --> Published : approve
        Published --> [*]
    """

    static let pie = """
    pie title Where the time goes
        "Writing" : 45
        "Reading" : 25
        "Editing" : 20
        "Staring out the window" : 10
    """

    static let gantt = """
    gantt
        title Book plan
        dateFormat YYYY-MM-DD
        section Draft
        Outline       :done,    a1, 2026-01-05, 10d
        Chapters 1–4  :active,  a2, after a1, 30d
        section Revise
        Edit          :         a3, after a2, 20d
        Proofs        :crit,    a4, after a3, 7d
    """

    static let subgraphs = """
    flowchart TB
        subgraph Write
            a[Notes] --> b[Draft]
        end
        subgraph Ship
            c[Edit] --> d[(Archive)]
        end
        b --> c
        b -. later .-> d
    """

    /// One of every kind, by name.
    static let all: [(String, String)] = [
        ("flowchart", flowchart), ("sequence", sequence), ("mindmap", mindmap), ("timeline", timeline),
        ("class", classDiagram), ("state", stateDiagram), ("pie", pie), ("gantt", gantt), ("subgraphs", subgraphs),
    ]
}
