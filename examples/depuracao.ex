function subtotal(sequence item)
    integer valor = item[2] * item[3]
    return valor
end function

procedure calcular_total()
    sequence itens = {{"Caderno", 2, 12}, {"Caneta", 3, 4}}
    integer total = 0
    for i = 1 to length(itens) do
        sequence item = itens[i]
        total += subtotal(item)  -- F9 aqui. F11 entra em subtotal.
    end for
    printf(1, "Total = %d\n", total)
end procedure

calcular_total()
