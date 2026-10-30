// The `.megaignore` texts and file sets the IGNORE-1 table ports from
// `Sync_test.cpp` at v10.21.0 (`d1c0cb7`). They are exactly what each source
// test writes.

let nameFilterRules = """
  -:*.n*
  +:*.ni
  +N:*.nN
  -N:*.X*
  +N:*.Xi
  +sync:.megaignore
  """
let pathFilterRules = """
  -p:d*/d*
  +p:di*/di*
  +p:dL
  +p:dJ*
  +sync:.megaignore
  """
let targetSpecificRules = """
  -d:*a
  -f:*b
  -:*c
  +:*x*
  +sync:.megaignore
  """

let excludedIgnoreFiles = [
  "": "-N:f\n-:.megaignore\n+sync:.megaignore",
  "d": "-:f\n+sync:.megaignore",
  "e": "-:g\n+sync:.megaignore",
  "f": "+sync:.megaignore",
]
let excludedIgnoreFilesWithoutRoot = [
  "d": "-:f\n+sync:.megaignore",
  "e": "-:g\n+sync:.megaignore",
  "f": "+sync:.megaignore",
]
let deferredChangeFiles = [
  "": "-:?\n+sync:.megaignore",
  "0": "-:f\n+sync:.megaignore",
  "1": "-:g\n+sync:.megaignore",
]
let movedDownFiles = [
  "": "-:x\n+sync:.megaignore",
  "2": "-:.megaignore\n+sync:.megaignore",
]
let movedIntoExcludedRules = "-:d*\n-:f*\n\n+sync:.megaignore"
let movedIntoExcludedFiles = ["": movedIntoExcludedRules]
let movedUpFiles = [
  "0": "-:x\n+sync:.megaignore",
  "2/0": "-:.megaignore\n+sync:.megaignore",
  "": "+sync:.megaignore",
]
let renamedIgnoreFiles = [
  "d0": "+sync:.megaignore",
  "d1": "+sync:.megaignore",
  "": "+:.*\n+sync:.megaignore",
]
let renamedIgnoreFilesWithXExcluded = [
  "d0": "-:x\n+sync:.megaignore",
  "d1": "+sync:.megaignore",
  "": "+:.*\n+sync:.megaignore",
]
let renamedIgnoreFilesWithBothExcluded = [
  "d0": "-:x\n+sync:.megaignore",
  "d1": "-:y\n+sync:.megaignore",
  "": "+:.*\n+sync:.megaignore",
]

let cloudExcludedFiles = [
  "0": "-:f\n+sync:.megaignore",
  "1": "#",
  "": "-:1\n-:.megaignore\n+sync:.megaignore",
]
let cloudMovedDownFiles = [
  "": "-:fa\n+sync:.megaignore",
  "c": "-:.megaignore\n+sync:.megaignore",
]
let cloudMovedDownFilesAfter = [
  "a": "-:fa\n+sync:.megaignore",
  "c/d": "-:.megaignore\n+sync:.megaignore",
]
let cloudMovedUpFiles = [
  "a": "-:fa\n+sync:.megaignore",
  "c/d": "-:.megaignore\n+sync:.megaignore",
  "": "+sync:.megaignore",
]
let cloudMovedUpFilesAfter = [
  "": "-:fa\n+sync:.megaignore",
  "c": "-:.megaignore\n+sync:.megaignore",
]
let cloudMoveToIgnoredFiles = [
  "x": "exclude-smaller:2\n+sync:.megaignore",
  "": "-:d\n+sync:.megaignore",
]
