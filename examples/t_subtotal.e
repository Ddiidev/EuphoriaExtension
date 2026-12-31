-- Run with eui -batch t_subtotal.e -all or from the VS Code Testing view.
include std/unittest.e

function subtotal(sequence item)
    return item[2] * item[3]
end function

test_equal("Two notebooks", 24, subtotal({"Notebook", 2, 12}))
test_equal("Three pens", 12, subtotal({"Pen", 3, 4}))
test_equal("Zero quantity", 0, subtotal({"Pencil", 0, 5}))

test_report()
