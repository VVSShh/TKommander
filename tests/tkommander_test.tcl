package require tcltest
namespace import ::tcltest::*

namespace eval fm { variable noMain 1 }
source [file join [file dirname [file dirname [info script]]] tkommander.tcl]

proc tempRoot {} {
    set root [file join [tcltest::temporaryDirectory] "tkm-[pid]-[clock seconds]-[clock clicks]"]
    file mkdir $root
    return $root
}

proc cleanupRoot {root} {
    if {[file isdirectory $root]} {
        file delete -force -- $root
    }
}

test copy-file-to-directory "Copy a regular file into a directory" -body {
    set root [tempRoot]
    set src [file join $root source.txt]
    set dst [file join $root target]
    set fd [open $src w]
    puts -nonewline $fd "hello"
    close $fd
    file mkdir $dst
    fm::copyItem $src $dst
    set fd [open [file join $dst source.txt] r]
    set data [read $fd]
    close $fd
    cleanupRoot $root
    set data
} -result hello

test copy-directory-merges "Merge source directory contents into destination" -body {
    set root [tempRoot]
    set src [file join $root src]
    set dst [file join $root dst]
    file mkdir $src
    file mkdir $dst
    set fd [open [file join $src one.txt] w]
    puts -nonewline $fd "one"
    close $fd
    set fd [open [file join $dst two.txt] w]
    puts -nonewline $fd "two"
    close $fd
    fm::copyItem $src $dst
    set ok [expr {[file exists [file join $dst one.txt]] &&
                  [file exists [file join $dst two.txt]]}]
    cleanupRoot $root
    set ok
} -result 1

test copy-symbolic-link "Preserve a symbolic link while copying" -body {
    set root [tempRoot]
    set target [file join $root target.txt]
    set link [file join $root source.link]
    set fd [open $target w]
    close $fd
    if {[catch {file link -symbolic $link $target}]} {
        cleanupRoot $root
        return 0
    }
    fm::copyItem $link [file join $root copied.link]
    set ok [expr {[file type [file join $root copied.link]] eq "link"}]
    cleanupRoot $root
    set ok
} -result 1

test write-file-keeps-directory "Write file contents atomically" -body {
    set root [tempRoot]
    set path [file join $root data.txt]
    fm::writeFile $path "new data"
    set fd [open $path r]
    set data [read $fd]
    close $fd
    cleanupRoot $root
    set data
} -result {new data}

test tree-size-counts-content "Count files, directories, and bytes recursively" -body {
    set root [tempRoot]
    set fd [open [file join $root a.txt] w]
    puts -nonewline $fd "abc"
    close $fd
    lassign [fm::treeSize $root] files dirs bytes
    cleanupRoot $root
    expr {$files == 1 && $dirs == 1 && $bytes == 3}
} -result 1

cleanupTests
