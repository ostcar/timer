module Period exposing (Current(..), ID, Period, State, byYearMonth, fetch, filterYearMonth, idEncoder, idToString, sort, stateComment)

import Duration
import Http
import Json.Decode as Decode exposing (Decoder, bool, int, string)
import Json.Decode.Pipeline exposing (optional, required)
import Json.Encode as Encode
import Time
import YearMonth exposing (YearMonthSelect(..))


type Current
    = Stopped
    | Started Time.Posix String


type alias Period =
    { id : ID
    , start : Time.Posix
    , duration : Duration.Duration
    , comment : String
    , billed : Bool
    }


periodDecoder : Decoder Period
periodDecoder =
    Decode.succeed Period
        |> required "id" idDecoder
        |> required "start" timeDecoder
        |> required "duration" durationDecoder
        |> optional "comment" string ""
        |> required "billed" bool


periodListDecoder : Decoder (List Period)
periodListDecoder =
    Decode.list periodDecoder


type alias State =
    { current : Current
    , periods : List Period
    }


stateDecoder : Decoder State
stateDecoder =
    (Decode.succeed ServerState
        |> required "running" bool
        |> required "start" timeDecoder
        |> optional "comment" string ""
        |> required "periods" periodListDecoder
    )
        |> Decode.map serverStateToState


stateComment : State -> String
stateComment state =
    case state.current of
        Stopped ->
            ""

        Started _ text ->
            text


type alias ServerState =
    { running : Bool
    , start : Time.Posix
    , comment : String
    , periods : List Period
    }


serverStateToState : ServerState -> State
serverStateToState data =
    let
        current =
            if data.running then
                Started data.start data.comment

            else
                Stopped
    in
    { current = current
    , periods = data.periods
    }


type ID
    = ID Int


idToString : ID -> String
idToString (ID id) =
    String.fromInt id


idDecoder : Decoder ID
idDecoder =
    Decode.map ID int


idEncoder : ID -> Encode.Value
idEncoder (ID id) =
    Encode.int id


timeDecoder : Decoder Time.Posix
timeDecoder =
    Decode.map (\n -> n * 1000 |> Time.millisToPosix) int


durationDecoder : Decoder Duration.Duration
durationDecoder =
    Decode.map (\n -> n |> toFloat |> Duration.seconds) int


fetch : (Result Http.Error State -> msg) -> Cmd msg
fetch result =
    Http.get
        { url = "/api/period"
        , expect =
            stateDecoder
                |> Http.expectJson result
        }


sort : List Period -> List Period
sort periods =
    periods
        |> List.sortBy (\p -> Time.posixToMillis p.start)
        |> List.reverse


filterYearMonth : Time.Zone -> YearMonth.YearMonthSelect -> List Period -> List Period
filterYearMonth zone ym periods =
    case ym of
        YearMonth.All ->
            periods

        _ ->
            List.filter (\p -> YearMonth.fromPosix zone p.start == ym) periods


byYearMonth : Time.Zone -> List Period -> List ( String, List Period )
byYearMonth zone periods =
    List.foldl
        (\period acc ->
            let
                myIdx =
                    YearMonth.fromPosix zone period.start
                        |> YearMonth.toString
            in
            case acc of
                ( idx, elements ) :: rest ->
                    if idx == myIdx then
                        ( idx, period :: elements ) :: rest

                    else
                        ( myIdx, [ period ] ) :: acc

                [] ->
                    [ ( myIdx, [ period ] ) ]
        )
        []
        periods
